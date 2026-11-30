"""Claude as teacher: turn a folder of photos into an open-vocabulary YOLO training set.

  A NAME    Claude lists every visible object (structured JSON, no fixed class list)
  B GROUND  YOLOE text prompts draw a box for each name
  C VERIFY  Claude checks the crops, several per request (yes / no / it's actually X)
  D WRITE   images/, labels/, classes.json, data.yaml, raw/<stem>.json
  E COST    every call's tokens and the running $ (cost_log.jsonl), estimate for N photos

Run from the repo root (see README.md for the full command):
  ./models/claude-teacher/run.sh label.py --dry-run
  ./models/claude-teacher/run.sh label.py --images ~/Desktop/blinder-photos --model claude-haiku-5-5
"""

from __future__ import annotations

import argparse
import asyncio
import sys
import tempfile
import urllib.request
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from teacher.claude import AnthropicTransport, Budget, Teacher  # noqa: E402
from teacher.config import DEFAULT_MODEL, DEFAULT_OUT, DRY_RUN_IMAGES, MODELS, YOLOE_URL, YOLOE_WEIGHTS, read_api_key  # noqa: E402
from teacher.cost import CostTracker  # noqa: E402
from teacher.dataset import DatasetWriter  # noqa: E402
from teacher.ground import DEFAULT_CONF  # noqa: E402
from teacher.images import list_images  # noqa: E402
from teacher.pipeline import Pipeline, make_jobs, print_estimate  # noqa: E402

PILOT = 3  # photos run before a big job stops for approval (rerun with --yes to continue)


def ensure_weights(path: Path) -> Path:
    """YOLOE weights; download from the ultralytics assets v8.3.0 release if missing or truncated."""
    if path.is_file() and path.stat().st_size > 30_000_000:
        return path
    path.parent.mkdir(parents=True, exist_ok=True)
    part = path.with_name(path.name + ".claude-teacher.part")
    print(f"Downloading {YOLOE_URL} -> {path}")
    urllib.request.urlretrieve(YOLOE_URL, part)
    part.replace(path)
    return path


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--images", type=Path, help="folder of photos (jpg/png/heic)")
    ap.add_argument("--out", type=Path, default=None, help=f"dataset folder (default {DEFAULT_OUT})")
    ap.add_argument("--model", default=DEFAULT_MODEL, help=f"one of {', '.join(MODELS)} (default {DEFAULT_MODEL})")
    ap.add_argument("--effort", default="low", choices=["low", "medium", "high", "xhigh", "max"], help="Claude effort (default low)")
    ap.add_argument("--concurrency", type=int, default=8, help="parallel Claude calls (default 8)")
    ap.add_argument("--conf", type=float, default=DEFAULT_CONF, help=f"YOLOE confidence floor (default {DEFAULT_CONF})")
    ap.add_argument("--crops-per-request", type=int, default=12)
    ap.add_argument("--val-frac", type=float, default=0.2, help="share of photos in val (by image)")
    ap.add_argument("--test-frac", type=float, default=0.0, help="share of photos held out in test (by image), e.g. 0.1")
    ap.add_argument("--max-side", type=int, default=1568, help="resize photos so the long side is at most this (px)")
    ap.add_argument("--budget", type=float, default=None, help="hard cap in $ for everything logged in <out>/cost_log.jsonl")
    ap.add_argument("--first-wave", type=int, default=150, help="--batch: photos in the first (measuring) wave")
    ap.add_argument("--max-wave", type=int, default=600, help="--batch: max photos per later wave")
    ap.add_argument("--limit", type=int, default=None, help="only the first N photos")
    ap.add_argument("--estimate-n", type=int, default=None, help="print the cost estimate for this many photos")
    ap.add_argument("--batch", action="store_true", help="Message Batches API (half price, slower)")
    ap.add_argument("--yes", action="store_true", help=f"spend on more than {PILOT} photos without stopping after the pilot")
    ap.add_argument("--redo", action="store_true", help="relabel photos already in the dataset")
    ap.add_argument("--no-fallback", action="store_true", help="turn off the server-side refusal fallback")
    ap.add_argument("--device", default=None, help="YOLOE device (default mps/cuda/cpu)")
    ap.add_argument("--dry-run", action="store_true", help=f"canned Claude answers on {PILOT} photos from door-yolo val; no API key, no cost")
    args = ap.parse_args(argv)

    if args.model not in MODELS:
        ap.error(f"--model must be one of {MODELS}")

    if args.dry_run:
        images_dir = args.images or DRY_RUN_IMAGES
        out = args.out or Path(tempfile.mkdtemp(prefix="claude-teacher-dry-"))
        limit = args.limit or PILOT
    else:
        if args.images is None:
            ap.error("--images is required (or use --dry-run)")
        images_dir = args.images.expanduser()
        out = args.out or DEFAULT_OUT
        limit = args.limit

    images_dir, out = images_dir.resolve(), out.resolve()
    paths = list_images(images_dir)
    if not paths:
        print(f"No photos found in {images_dir}")
        return 1
    all_jobs = make_jobs(paths)
    jobs = all_jobs[:limit] if limit else all_jobs

    writer = DatasetWriter(out, val_frac=args.val_frac, test_frac=args.test_frac)
    tracker = CostTracker(log_path=out / "cost_log.jsonl")
    if tracker.load():
        print(f"Resuming: ${tracker.total:.4f} already spent in {out} ({len(tracker.records)} calls)")

    if args.dry_run:
        from teacher.fake import FakeTransport

        transport = FakeTransport()
        print(f"DRY RUN: canned Claude answers, usage tokens ESTIMATED, nothing is sent. Output: {out}")
    else:
        key = read_api_key()
        if not key:
            print("ANTHROPIC_API_KEY is empty in ~/blinder/.env - nothing sent. Use --dry-run to test the wiring.")
            return 2
        transport = AnthropicTransport(key)
        del key
        pending = [j for j in jobs if args.redo or not writer.done(j.stem)]
        if len(pending) > PILOT and not args.yes and not args.batch:
            print(
                f"{len(pending)} photos to label: running a {PILOT}-photo pilot first to measure cost. "
                "Rerun with --yes to label the rest (finished photos are skipped)."
            )
            jobs = pending[:PILOT]
            args.estimate_n = args.estimate_n or len(pending)
        if args.batch and len(pending) > PILOT and not args.yes:
            print(f"--batch on {len(pending)} photos needs --yes (run a small pilot without --batch first to see the cost).")
            return 3

    budget = Budget(args.budget, tracker) if args.budget is not None else None
    teacher = Teacher(transport, args.model, tracker, effort=args.effort, refusal_fallback=not args.no_fallback, budget=budget)
    if budget is not None:
        print(f"Hard budget ${budget.cap:.2f} (spent so far ${tracker.total:.4f})")

    from teacher.ground import Grounder

    grounder = Grounder(ensure_weights(YOLOE_WEIGHTS), conf=args.conf, device=args.device)

    print(f"{len(jobs)} photo(s) from {images_dir} | model {args.model} effort {args.effort} | YOLOE conf {args.conf} on {grounder.device} | out {out}")
    if args.batch and not args.dry_run:
        from teacher.batch import BatchRunner

        teacher.budget = None  # the batch runner checks the budget per batch (worst case of the whole batch)
        runner = BatchRunner(
            transport.client,  # type: ignore[attr-defined]
            teacher,
            grounder.ground,
            writer,
            crops_per_request=args.crops_per_request,
            budget=budget,
            first_wave=args.first_wave,
            max_wave=args.max_wave,
            max_side=args.max_side,
        )
        outcomes = asyncio.run(runner.run(jobs, redo=args.redo))
    else:
        pipe = Pipeline(
            teacher,
            grounder.ground,
            writer,
            concurrency=args.concurrency,
            crops_per_request=args.crops_per_request,
            estimate_after=min(PILOT, len(jobs)),
            estimate_n=args.estimate_n,
            max_side=args.max_side,
        )
        outcomes = asyncio.run(pipe.run(jobs, redo=args.redo))

    status = Counter(o.status for o in outcomes)
    tok = tracker.tokens()
    print("\n=== Summary ===")
    print("photos:", dict(status), "| dataset:", writer.counts(), f"| classes: {len(writer.names)}")
    print(f"calls: {len(tracker.records)} | tokens in={tok.input} out={tok.output} cache_read={tok.cache_read} cache_write={tok.cache_write}")
    print(f"cost: ${tracker.total:.4f}{' (ESTIMATED, dry run)' if args.dry_run else ''}" + (f" of ${budget.cap:.2f} cap" if budget else ""))
    n = args.estimate_n or len(all_jobs)
    print_estimate(tracker, n, label=" (dry-run token estimate)" if args.dry_run else "")
    print(f"data.yaml: {out / 'data.yaml'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
