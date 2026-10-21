"""Fine-tune a small Ultralytics YOLO detector on the Open Images door dataset.

Runs on the Apple-silicon GPU (PyTorch MPS). Two steps:

    uv run python train.py --measure        # 1 epoch, times it and suggests an epoch count
    uv run python train.py --epochs 40      # the real run, with early stopping (--patience)

The best checkpoint is copied to export/door-yolo.pt (used by the server's object worker and
by export_coreml.py) and the run's facts are written to export/train_info.json.
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import platform
import shutil
import time
from datetime import UTC, datetime
from pathlib import Path

import torch
import yaml
import ultralytics
from ultralytics import YOLO
from ultralytics.utils.downloads import attempt_download_asset

HERE = Path(__file__).resolve().parent
DATA_YAML = HERE / "data" / "data.yaml"
RUNS = HERE / "runs"
EXPORT = HERE / "export"
WEIGHTS = HERE / "weights"  # downloaded base checkpoints (gitignored)

# Newest first; nano models because the detector runs on the phone's Neural Engine.
CANDIDATES = ("yolo26n.pt", "yolo11n.pt")


def pick_base_model(preferred: str | None) -> Path:
    """Return the newest nano detector whose weights actually download."""
    WEIGHTS.mkdir(exist_ok=True)
    if preferred and Path(preferred).exists():
        return Path(preferred)  # a local checkpoint, e.g. export/door-yolo.pt for a fine-tune round
    for name in [preferred] if preferred else CANDIDATES:
        path = WEIGHTS / name
        try:
            attempt_download_asset(path)
        except Exception as exc:
            print(f"  {name}: not available ({exc})")
            continue
        if path.exists() and path.stat().st_size > 1_000_000:
            return path
        print(f"  {name}: download produced no usable file")
    raise SystemExit("No base model could be downloaded")


def train(base: Path, epochs: int, name: str, args: argparse.Namespace) -> tuple[Path, float]:
    model = YOLO(str(base))
    started = time.time()
    model.train(
        data=str(DATA_YAML),
        epochs=epochs,
        imgsz=args.imgsz,
        batch=args.batch,
        device=args.device,
        workers=args.workers,
        patience=args.patience,
        project=str(RUNS),
        name=name,
        exist_ok=True,
        seed=0,
        cos_lr=True,
        close_mosaic=max(1, min(10, epochs // 4)),
        optimizer=args.optimizer,  # "auto" picks AdamW and IGNORES lr0 on short runs
        lr0=args.lr0,
        warmup_epochs=args.warmup,
        plots=True,
        verbose=True,
    )
    return RUNS / name, time.time() - started


def epoch_time(run_dir: Path) -> float | None:
    """Seconds the first epoch took (Ultralytics writes cumulative seconds in the 'time' column)."""
    results = run_dir / "results.csv"
    if not results.exists():
        return None
    with open(results, newline="") as f:
        rows = list(csv.DictReader(f))
    try:
        return float(rows[0]["time"]) if rows else None
    except (KeyError, ValueError):
        return None


def cumulative_seconds(run_dir: Path) -> float | None:
    """Total training time so far (the 'time' column is cumulative), including any resumed part."""
    results = run_dir / "results.csv"
    if not results.exists():
        return None
    with open(results, newline="") as f:
        rows = list(csv.DictReader(f))
    try:
        times = [float(r["time"]) for r in rows]
    except (KeyError, ValueError):
        return None
    # Ultralytics restarts the 'time' column when a run is resumed: add up each segment.
    total, previous = 0.0, 0.0
    for t in times:
        if t < previous:
            total += previous
        previous = t
    return total + previous if times else None


def epochs_run(run_dir: Path) -> int:
    results = run_dir / "results.csv"
    if not results.exists():
        return 0
    with open(results, newline="") as f:
        return sum(1 for _ in csv.DictReader(f))


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--model", default=None, help="base checkpoint (default: newest available nano model)")
    ap.add_argument("--epochs", type=int, default=40)
    ap.add_argument("--measure", action="store_true", help="train 1 epoch only and suggest an epoch count")
    ap.add_argument("--budget-min", type=float, default=90, help="time budget used for the suggestion")
    ap.add_argument("--imgsz", type=int, default=640)
    ap.add_argument("--batch", type=int, default=16)
    ap.add_argument("--workers", type=int, default=6)
    ap.add_argument("--patience", type=int, default=12, help="early stopping: epochs without val improvement")
    ap.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    ap.add_argument("--name", default="door", help="run folder under runs/ (keep earlier runs apart)")
    ap.add_argument("--optimizer", default="auto", help="auto | SGD | AdamW (set it explicitly for --lr0 to apply)")
    ap.add_argument("--lr0", type=float, default=0.01, help="start learning rate (lower it to fine-tune a trained model)")
    ap.add_argument("--warmup", type=float, default=3.0, help="warm-up epochs (0 when fine-tuning a trained model)")
    ap.add_argument("--resume", action="store_true",
                    help="continue the interrupted run in runs/door from its last.pt (same settings)")
    args = ap.parse_args()

    if not DATA_YAML.exists():
        raise SystemExit("data/data.yaml is missing: run fetch_dataset.py first")

    base = pick_base_model(args.model)
    print(f"Base model: {base.name}  device: {args.device}")

    if args.measure:
        run_dir, wall = train(base, 1, "measure", args)
        # results.csv holds the epoch's own time (train + val); the wall time also includes one-time
        # setup and the final validation of the best model.
        epoch_seconds = epoch_time(run_dir) or wall
        # Leave ~10 % of the budget for the final validation pass and the plots.
        suggested = max(10, min(150, math.floor(args.budget_min * 60 * 0.9 / epoch_seconds)))
        info = {"base_model": base.name, "seconds_per_epoch": round(epoch_seconds, 1),
                "wall_seconds_incl_setup": round(wall, 1), "suggested_epochs": suggested,
                "budget_min": args.budget_min}
        (run_dir / "timing.json").write_text(json.dumps(info, indent=2))
        print(json.dumps(info, indent=2))
        return

    if args.resume:
        last = RUNS / "door" / "weights" / "last.pt"
        if not last.exists():
            raise SystemExit(f"nothing to resume: {last} is missing")
        YOLO(str(last)).train(resume=True)  # Ultralytics restores epochs, patience, lr schedule...
        run_dir = RUNS / "door"
        saved = yaml.safe_load((run_dir / "args.yaml").read_text())
        args.epochs, args.patience = int(saved["epochs"]), int(saved["patience"])
        base = Path(f"{Path(str(saved['model'])).name} (resumed run)")
        seconds = cumulative_seconds(run_dir) or 0.0
    else:
        run_dir, seconds = train(base, args.epochs, args.name, args)
    best = run_dir / "weights" / "best.pt"
    if not best.exists():
        raise SystemExit(f"training produced no {best}")
    EXPORT.mkdir(exist_ok=True)
    shutil.copy2(best, EXPORT / "door-yolo.pt")

    info = {
        "base_model": base.name,
        "epochs_requested": args.epochs,
        "epochs_run": epochs_run(run_dir),
        "early_stopping_patience": args.patience,
        "train_minutes": round(seconds / 60, 1),
        "imgsz": args.imgsz,
        "batch": args.batch,
        "device": args.device,
        "machine": f"{platform.machine()} {platform.platform()}",
        "torch": torch.__version__,
        "ultralytics": ultralytics.__version__,
        "finished_at": datetime.now(UTC).isoformat(timespec="seconds"),
    }
    (EXPORT / "train_info.json").write_text(json.dumps(info, indent=2) + "\n")
    print(json.dumps(info, indent=2))
    print(f"Best weights copied to {EXPORT / 'door-yolo.pt'}")


if __name__ == "__main__":
    main()
