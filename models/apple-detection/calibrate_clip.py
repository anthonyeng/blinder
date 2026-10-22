"""Calibrate the phone's MobileCLIP matching on real photos (doors / no doors).

    uv run python calibrate_clip.py        # -> export/clip_calibration.json (+ a summary)

The photos are the held-out Open Images validation split of models/door-yolo (195 with doors,
49 without; never used to build anything here). Each photo is scored the way the phone scores a
frame: the whole image and a 3x3 grid, each resized to 256x256 (stretched, like Vision's
`.scaleFill`), against the default focus list plus the background prompts. A softmax over
`scale * cosine` turns cosines into probabilities. We then pick the probability threshold that
keeps false "door" matches rare on door-free photos and regions, and report what it finds.
Only "door" has ground truth here, so the threshold is calibrated on doors and used for all items.
"""

from __future__ import annotations

import json
import struct
from pathlib import Path

import coremltools as ct
import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
DOOR_DATA = HERE.parent / "door-yolo" / "data"
IMAGE_MODEL = HERE / "weights" / "mobileclip_s0_image.mlpackage"
EMBEDDINGS = HERE / "export" / "VocabularyEmbeddings.bin"
VOCABULARY = HERE.parents[1] / "shared" / "vocabulary.json"
OUT = HERE / "export" / "clip_calibration.json"

SCALE = 100.0  # CLIP's learned logit scale (MobileCLIP keeps ~100)
GRID = 3
COVER = 0.3  # a grid cell "has a door" when door boxes cover >= 30% of it


def read_embeddings() -> dict[str, np.ndarray]:
    data = EMBEDDINGS.read_bytes()
    assert data[:4] == b"BLVE"
    _version, dim, count = struct.unpack_from("<III", data, 4)
    offset, table = 16, {}
    for _ in range(count):
        (length,) = struct.unpack_from("<B", data, offset)
        item_id = data[offset + 1 : offset + 1 + length].decode()
        offset += 1 + length
        table[item_id] = np.frombuffer(data, "<f2", dim, offset).astype(np.float32)
        offset += 2 * dim
    return table


def regions(width: int, height: int) -> list[tuple[float, float, float, float]]:
    """Whole frame, then the 3x3 grid, as normalized (x1, y1, x2, y2)."""
    boxes = [(0.0, 0.0, 1.0, 1.0)]
    for row in range(GRID):
        for col in range(GRID):
            boxes.append((col / GRID, row / GRID, (col + 1) / GRID, (row + 1) / GRID))
    return boxes


def door_cover(cell: tuple[float, float, float, float], doors: list[tuple[float, float, float, float]]) -> float:
    """Fraction of the cell covered by door boxes (approximate: sum of overlaps, capped at 1)."""
    x1, y1, x2, y2 = cell
    area = (x2 - x1) * (y2 - y1)
    covered = 0.0
    for dx1, dy1, dx2, dy2 in doors:
        w, h = min(x2, dx2) - max(x1, dx1), min(y2, dy2) - max(y1, dy1)
        if w > 0 and h > 0:
            covered += w * h
    return min(1.0, covered / area)


def main() -> None:
    model = ct.models.MLModel(str(IMAGE_MODEL), compute_units=ct.ComputeUnit.CPU_AND_NE)
    table = read_embeddings()
    focus = json.loads(VOCABULARY.read_text())["default_focus"]
    ids = focus + [k for k in table if k.startswith("_bg:")]
    text = np.stack([table[i] for i in ids])
    door = ids.index("door")

    samples: list[dict[str, float | bool | str]] = []
    labels = sorted((DOOR_DATA / "labels" / "val").glob("*.txt"))
    for label in labels:
        photo = DOOR_DATA / "images" / "val" / f"{label.stem}.jpg"
        if not photo.exists():
            continue
        doors = []
        for line in label.read_text().split("\n"):
            if line.strip():
                _, cx, cy, w, h = map(float, line.split())
                doors.append((cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2))
        image = Image.open(photo).convert("RGB")
        for index, (x1, y1, x2, y2) in enumerate(regions(*image.size)):
            crop = image.crop((x1 * image.width, y1 * image.height, x2 * image.width, y2 * image.height))
            out = model.predict({"image": crop.resize((256, 256), Image.Resampling.BILINEAR)})
            vector = np.asarray(next(iter(out.values())), dtype=np.float32).reshape(-1)
            vector /= np.linalg.norm(vector)
            cosines = text @ vector
            logits = SCALE * cosines
            probs = np.exp(logits - logits.max())
            probs /= probs.sum()
            truth = bool(doors) if index == 0 else door_cover((x1, y1, x2, y2), doors) >= COVER
            samples.append({"photo": label.stem, "whole": index == 0, "door": truth,
                            "prob": float(probs[door]), "cos": float(cosines[door]),
                            "top": ids[int(np.argmax(probs))]})

    def rates(threshold: float, whole: bool) -> dict[str, float]:
        group = [s for s in samples if s["whole"] == whole]
        positives = [s for s in group if s["door"]]
        negatives = [s for s in group if not s["door"]]
        hits = [s for s in group if s["prob"] >= threshold]
        true_hits = sum(1 for s in hits if s["door"])
        return {
            "threshold": threshold,
            "recall": round(sum(1 for s in positives if s["prob"] >= threshold) / max(1, len(positives)), 3),
            "false_alarm_rate": round(sum(1 for s in negatives if s["prob"] >= threshold) / max(1, len(negatives)), 3),
            "precision": round(true_hits / max(1, len(hits)), 3),
            "n_pos": len(positives),
            "n_neg": len(negatives),
        }

    door_free = {s["photo"] for s in samples if s["whole"] and not s["door"]}

    def clean_false_alarms(threshold: float) -> float:
        """Grid cells of door-free photos named "door": the honest false-alarm rate (cells next to
        a real door in a door photo often show part of it, so they are not counted here)."""
        cells = [s for s in samples if not s["whole"] and s["photo"] in door_free]
        return round(sum(1 for s in cells if s["prob"] >= threshold) / max(1, len(cells)), 3)

    thresholds = (0.2, 0.3, 0.4, 0.5, 0.6, 0.7)
    table_rows = {
        "whole": [rates(t, True) for t in thresholds],
        "grid": [rates(t, False) | {"false_alarm_rate_door_free_photos": clean_false_alarms(t)} for t in thresholds],
    }
    # The lowest threshold that names a door in at most 2% of the regions of door-free photos
    # AND is right at least 65% of the time when it names one (cells beside a door included):
    # a wrong name on the family dashboard is worse than a missed one, and YOLO plus the door
    # model cover the rest.
    chosen = next(
        (
            r["threshold"]
            for r in table_rows["grid"]
            if r["false_alarm_rate_door_free_photos"] <= 0.02 and r["precision"] >= 0.65
        ),
        0.7,
    )
    result = {
        "scale": SCALE,
        "threshold": chosen,
        "photos": len({s["photo"] for s in samples}),
        "focus": focus,
        "background": [k for k in ids if k.startswith("_bg:")],
        "rows": table_rows,
    }
    OUT.write_text(json.dumps(result, indent=2) + "\n")
    for kind, rows in table_rows.items():
        for r in rows:
            print(kind, r)
    print("chosen threshold:", chosen)


if __name__ == "__main__":
    main()
