"""Dataset statistics from <out>/raw/*.json (+ cost_log.jsonl) -> stats.json and a printed summary.

  ./models/claude-teacher/run.sh stats.py [--out models/claude-teacher/data/dataset]
"""

from __future__ import annotations

import argparse
import json
import statistics
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", type=Path, default=HERE / "data" / "dataset")
    ap.add_argument("--top", type=int, default=50)
    args = ap.parse_args()
    out = args.out.resolve()

    raws = [json.loads(p.read_text()) for p in sorted((out / "raw").glob("*.json"))]
    splits = Counter(r.get("split") or "none (no box kept)" for r in raws)
    names_per_image = [len(r["name"]["objects"]) for r in raws]
    grounded = sum(len(r["grounded"]) for r in raws)
    labels = [lb for r in raws for lb in r["labels"]]
    status = Counter(lb["status"] for lb in labels)
    box_names = Counter(lb["name"] for lb in labels)
    image_names = Counter(n for r in raws for n in {lb["name"] for lb in r["labels"]})
    claude_names = sum(names_per_image)
    confirmed_names = sum(len({lb["asked_as"] for lb in r["labels"] if lb["status"] == "confirmed"}) for r in raws)
    any_box_names = sum(len({lb["asked_as"] for lb in r["labels"]}) for r in raws)
    grounded_names = sum(len({g["name"] for g in r["grounded"]}) for r in raws)
    verdicts = Counter(v["verdict"] for r in raws for call in r["verify"] for v in call["verdicts"])
    all_claude_names = Counter(o["name"] for r in raws for o in r["name"]["objects"])

    cost = {}
    log = out / "cost_log.jsonl"
    if log.is_file():
        rows = [json.loads(x) for x in log.read_text().splitlines() if x.strip()]
        per_phase = Counter()
        for row in rows:
            per_phase[row["phase"]] += row["cost"]
        total = sum(row["cost"] for row in rows)
        cost = {
            "total_usd": round(total, 4),
            "calls": len(rows),
            "by_phase_usd": {k: round(v, 4) for k, v in per_phase.items()},
            "per_labelled_photo_usd": round(total / max(1, len(raws)), 5),
            "tokens": {k: sum(row["usage"][k] for row in rows) for k in ("input", "output", "cache_read", "cache_write")},
        }
    skipped = Counter()
    if (out / "refusals.jsonl").is_file():
        for line in (out / "refusals.jsonl").read_text().splitlines():
            if line.strip():
                skipped[json.loads(line)["reason"]] += 1

    groups: Counter[str] = Counter()
    sel = HERE / "data" / "photos_selection.json"
    if sel.is_file():
        by_stem = {Path(x["file"]).stem: x["group"] for x in json.loads(sel.read_text())}
        groups = Counter(by_stem.get(r["stem"], "other") for r in raws if r.get("split"))

    stats = {
        "photos_processed": len(raws),
        "photos_by_split": dict(splits),
        "photos_skipped": dict(skipped),
        "labelled_photos_by_scene_group": dict(groups),
        "boxes": len(labels),
        "boxes_confirmed": status.get("confirmed", 0),
        "boxes_corrected": status.get("corrected", 0),
        "boxes_per_labelled_image": round(len(labels) / max(1, sum(v for k, v in splits.items() if k in ("train", "val", "test"))), 2),
        "distinct_box_names": len(box_names),
        "distinct_claude_names": len(all_claude_names),
        "claude_names_per_image": {
            "mean": round(statistics.mean(names_per_image), 2) if raws else 0,
            "median": statistics.median(names_per_image) if raws else 0,
            "max": max(names_per_image) if raws else 0,
        },
        "claude_names_total": claude_names,
        "pct_claude_names_with_yoloe_box": round(100 * grounded_names / max(1, claude_names), 1),
        "pct_claude_names_with_confirmed_box": round(100 * confirmed_names / max(1, claude_names), 1),
        "pct_claude_names_with_kept_box": round(100 * any_box_names / max(1, claude_names), 1),
        "yoloe_boxes_checked": grounded,
        "verify_verdicts": dict(verdicts),
        f"top_{args.top}_names_by_boxes": [[n, c, image_names[n]] for n, c in box_names.most_common(args.top)],
        "cost": cost,
    }
    (out / "stats.json").write_text(json.dumps(stats, indent=1))
    print(json.dumps({k: v for k, v in stats.items() if not k.startswith("top_")}, indent=1))
    print(f"\nTop {args.top} names (boxes / images):")
    print(", ".join(f"{n} {c}/{i}" for n, c, i in stats[f"top_{args.top}_names_by_boxes"]))
    print(f"\nwritten {out / 'stats.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
