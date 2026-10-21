"""Hard-negative mining: add door-LIKE images that contain no door to the training split.

Found in testing: the first model reported "doors" at 0.57-0.76 confidence in plain grey,
white, dark and wood-coloured frames (a blank wall, a ceiling, a covered lens). Open Images
negatives are ordinary photos, so the model never saw a large featureless area that is NOT a door.

This script writes ~300 such images into data/images/train with EMPTY label files:
  - flat colours and gradients, with a little sensor-like noise
  - heavily blurred crops of real photos that have no door (out-of-focus walls)
  - synthetic wood grain, brick and tile textures (textured walls)
Then fine-tune from the current best weights:  uv run python train.py --model export/door-yolo.pt ...

    uv run python add_hard_negatives.py [--count 300] [--seed 3]
"""

from __future__ import annotations

import argparse
import json
import random
from pathlib import Path

import cv2
import numpy as np

HERE = Path(__file__).resolve().parent
DATA = HERE / "data"
TRAIN_IMAGES = DATA / "images" / "train"
TRAIN_LABELS = DATA / "labels" / "train"
SIZE = 640


def noisy(img: np.ndarray, rng: np.random.Generator, sigma: float = 4.0) -> np.ndarray:
    return np.clip(img.astype(np.float32) + rng.normal(0, sigma, img.shape), 0, 255).astype(np.uint8)


def flat(rng: np.random.Generator) -> np.ndarray:
    colour = rng.integers(10, 245, 3)
    img = np.empty((SIZE, SIZE, 3), np.float32)
    img[:] = colour
    if rng.random() < 0.6:  # soft gradient, like light falling on a wall
        ramp = np.linspace(rng.uniform(0.6, 1.0), rng.uniform(0.6, 1.0), SIZE, dtype=np.float32)
        img *= ramp[:, None, None] if rng.random() < 0.5 else ramp[None, :, None]
    return noisy(np.clip(img, 0, 255).astype(np.uint8), rng, sigma=float(rng.uniform(1, 6)))


def blurred_photo(rng: np.random.Generator, negatives: list[Path]) -> np.ndarray | None:
    if not negatives:
        return None
    img = cv2.imread(str(negatives[int(rng.integers(len(negatives)))]))
    if img is None:
        return None
    h, w = img.shape[:2]
    side = int(min(h, w) * rng.uniform(0.3, 0.7))
    y, x = int(rng.integers(0, h - side + 1)), int(rng.integers(0, w - side + 1))
    crop = cv2.resize(img[y : y + side, x : x + side], (SIZE, SIZE))
    k = int(rng.integers(15, 45)) | 1
    return cv2.GaussianBlur(crop, (k, k), 0)


def wood(rng: np.random.Generator) -> np.ndarray:
    base = np.array(rng.integers([40, 60, 90], [110, 140, 200]), dtype=np.float32)  # BGR browns
    xs = np.arange(SIZE, dtype=np.float32)
    grain = np.sin(xs[None, :] / rng.uniform(3, 9) + 3 * np.sin(np.arange(SIZE)[:, None] / rng.uniform(40, 120)))
    img = base[None, None, :] * (0.85 + 0.15 * grain[..., None])
    if rng.random() < 0.5:
        img = np.rot90(img)
    return noisy(np.clip(img, 0, 255).astype(np.uint8), rng)


def bricks(rng: np.random.Generator) -> np.ndarray:
    mortar = np.array(rng.integers(150, 230, 3), dtype=np.uint8)
    img = np.empty((SIZE, SIZE, 3), np.uint8)
    img[:] = mortar
    bw, bh = int(rng.integers(50, 120)), int(rng.integers(20, 50))
    for row, y in enumerate(range(0, SIZE, bh)):
        offset = (bw // 2) * (row % 2)
        for x in range(-offset, SIZE, bw):
            colour = np.clip(np.array(rng.integers([30, 40, 90], [90, 100, 180])) + rng.integers(-15, 15), 0, 255)
            cv2.rectangle(img, (x + 2, y + 2), (x + bw - 2, y + bh - 2), [int(c) for c in colour], -1)
    return noisy(img, rng, 5)


def tiles(rng: np.random.Generator) -> np.ndarray:
    colour = np.array(rng.integers(120, 250, 3), dtype=np.uint8)
    img = np.empty((SIZE, SIZE, 3), np.uint8)
    img[:] = colour
    step = int(rng.integers(40, 130))
    line = [int(c) for c in np.clip(colour.astype(int) - int(rng.integers(30, 80)), 0, 255)]
    for p in range(0, SIZE, step):
        cv2.line(img, (p, 0), (p, SIZE), line, 2)
        cv2.line(img, (0, p), (SIZE, p), line, 2)
    return noisy(img, rng, 3)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--count", type=int, default=300)
    ap.add_argument("--seed", type=int, default=3)
    args = ap.parse_args()
    if not TRAIN_IMAGES.exists():
        raise SystemExit("data/images/train is missing: run fetch_dataset.py first")
    rng = np.random.default_rng(args.seed)
    random.seed(args.seed)

    # real photos without doors = the ones whose label file is empty
    negatives = [
        TRAIN_IMAGES / f"{p.stem}.jpg"
        for p in TRAIN_LABELS.glob("*.txt")
        if p.stat().st_size == 0 and (TRAIN_IMAGES / f"{p.stem}.jpg").exists() and not p.stem.startswith("hardneg_")
    ]
    makers = [("flat", flat), ("blurred_photo", None), ("wood", wood), ("bricks", bricks), ("tiles", tiles)]
    written: dict[str, int] = {}
    i = 0
    while sum(written.values()) < args.count:
        kind, make = makers[i % len(makers)]
        i += 1
        img = blurred_photo(rng, negatives) if make is None else make(rng)
        if img is None:
            continue
        name = f"hardneg_{kind}_{written.get(kind, 0):03d}"
        cv2.imwrite(str(TRAIN_IMAGES / f"{name}.jpg"), img, [cv2.IMWRITE_JPEG_QUALITY, 90])
        (TRAIN_LABELS / f"{name}.txt").write_text("")  # no door in this image
        written[kind] = written.get(kind, 0) + 1

    # Ultralytics caches the label scan: drop it so the new files are picked up
    for cache in (DATA / "labels").glob("*.cache"):
        cache.unlink()
    stats_path = HERE / "export" / "dataset_stats.json"
    stats = json.loads(stats_path.read_text())
    stats["hard_negatives_train"] = written
    stats_path.write_text(json.dumps(stats, indent=2) + "\n")
    print(f"added {sum(written.values())} hard negatives to the training split: {written}")


if __name__ == "__main__":
    main()
