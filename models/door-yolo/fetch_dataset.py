"""Build a YOLO-format door dataset from Open Images V7.

Only the two small Open Images splits are used (the train-split box CSV alone is ~2 GB):

    Open Images "test"       -> our train set
    Open Images "validation" -> our val set (held out; every reported metric comes from it)

For each split we keep every image that has at least one "Door" box, plus about 20 % negative
images (annotated images with no door at all) so the model learns to stay quiet. Images are
downloaded from the public CVDF bucket, resized so the long side is at most 640 px (we train at
640, so nothing is lost) and saved with their YOLO label files.

The script is idempotent and resumable: CSVs and images that already exist are not downloaded
again, and the image selection is stored in data/selection.json so a rerun picks the same images.

Usage:
    uv run python fetch_dataset.py
    uv run python fetch_dataset.py --max-train 4000 --max-val 1000 --workers 32
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import random
import sys
import time
import urllib.error
import urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent
DATA = HERE / "data"
RAW = DATA / "raw"
EXPORT = HERE / "export"

OI = "https://storage.googleapis.com/openimages"
CSV_URLS = {
    "classes": f"{OI}/v7/oidv7-class-descriptions-boxable.csv",
    "test_boxes": f"{OI}/v5/test-annotations-bbox.csv",
    "validation_boxes": f"{OI}/v5/validation-annotations-bbox.csv",
    "test_labels": f"{OI}/v5/test-annotations-human-imagelabels-boxable.csv",
    "validation_labels": f"{OI}/v5/validation-annotations-human-imagelabels-boxable.csv",
    "test_images": f"{OI}/2018_04/test/test-images-with-rotation.csv",
    "validation_images": f"{OI}/2018_04/validation/validation-images-with-rotation.csv",
}
IMAGE_URL = "https://open-images-dataset.s3.amazonaws.com/{subset}/{image_id}.jpg"

# our split name -> Open Images subset
SPLITS = {"train": "test", "val": "validation"}
CLASS_NAME = "door"
MAX_SIDE = 640
NEGATIVE_FRACTION = 0.20  # negatives as a share of the final split
SEED = 7


# --------------------------------------------------------------------------- box math


def _clip01(v: float) -> float:
    return min(1.0, max(0.0, v))


def oi_box_to_yolo(xmin: float, xmax: float, ymin: float, ymax: float) -> tuple[float, float, float, float] | None:
    """Open Images stores normalized corners (XMin, XMax, YMin, YMax).
    YOLO wants normalized center x, center y, width, height. Returns None for degenerate boxes."""
    x1, x2 = sorted((_clip01(xmin), _clip01(xmax)))
    y1, y2 = sorted((_clip01(ymin), _clip01(ymax)))
    w, h = x2 - x1, y2 - y1
    if w <= 1e-4 or h <= 1e-4:
        return None
    return ((x1 + x2) / 2, (y1 + y2) / 2, w, h)


def yolo_label_line(class_id: int, box: tuple[float, float, float, float]) -> str:
    cx, cy, w, h = box
    return f"{class_id} {cx:.6f} {cy:.6f} {w:.6f} {h:.6f}"


def negatives_for(n_positive: int, fraction: float = NEGATIVE_FRACTION) -> int:
    """How many negative images to add so they make up `fraction` of the split."""
    if n_positive <= 0 or fraction <= 0:
        return 0
    return round(n_positive * fraction / (1.0 - fraction))


# --------------------------------------------------------------------------- downloads


def download(url: str, dest: Path, retries: int = 10, timeout: float = 60.0) -> Path:
    """Download url to dest unless it is already complete (size matches Content-Length).
    An interrupted download is resumed from its .part file with an HTTP Range request."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".part")
    for attempt in range(retries):
        try:
            head = urllib.request.Request(url, method="HEAD")
            with urllib.request.urlopen(head, timeout=timeout) as r:
                expected = int(r.headers.get("Content-Length") or -1)
            if dest.exists() and dest.stat().st_size == expected:
                return dest
            have = tmp.stat().st_size if tmp.exists() else 0
            req = urllib.request.Request(url, headers={"Range": f"bytes={have}-"} if have else {})
            with urllib.request.urlopen(req, timeout=timeout) as r:
                resumed = have and r.status == 206
                with open(tmp, "ab" if resumed else "wb") as f:
                    while chunk := r.read(1 << 20):
                        f.write(chunk)
            if expected < 0 or tmp.stat().st_size == expected:
                tmp.replace(dest)
                return dest
            raise ConnectionError(f"short read: {tmp.stat().st_size} of {expected} bytes")
        except OSError as exc:  # URLError, SSL errors, resets and DNS failures are all OSErrors
            wait = min(60, 2**attempt)
            print(f"  retry {attempt + 1}/{retries} for {url}: {exc} (waiting {wait}s)", file=sys.stderr)
            time.sleep(wait)
    raise RuntimeError(f"could not download {url}")


def fetch_bytes(url: str, retries: int = 6, timeout: float = 60.0) -> bytes:
    for attempt in range(retries):
        try:
            with urllib.request.urlopen(url, timeout=timeout) as r:
                return r.read()
        except urllib.error.HTTPError as exc:
            if exc.code in (403, 404):  # the image is gone from the bucket; retrying won't help
                raise
            time.sleep(min(30, 2**attempt))
        except OSError:
            time.sleep(min(30, 2**attempt))
    raise RuntimeError(f"giving up on {url}")


# --------------------------------------------------------------------------- annotation parsing


@dataclass
class SubsetIndex:
    door_boxes: dict[str, list[tuple[float, float, float, float]]] = field(default_factory=lambda: defaultdict(list))
    excluded: set[str] = field(default_factory=set)  # images with group/depiction door boxes
    boxed_images: set[str] = field(default_factory=set)  # every image with at least one box
    door_label_images: set[str] = field(default_factory=set)  # verified "Door" image-level label
    upright: set[str] = field(default_factory=set)  # images needing no rotation
    license: dict[str, str] = field(default_factory=dict)
    author: dict[str, str] = field(default_factory=dict)


def resolve_door_label(classes_csv: Path) -> str:
    with open(classes_csv, newline="", encoding="utf-8") as f:
        for row in csv.reader(f):
            if len(row) >= 2 and row[1].strip().lower() == "door":
                return row[0]
    raise SystemExit("Could not find the 'Door' class in class-descriptions-boxable.csv")


def index_subset(subset: str, door_label: str) -> SubsetIndex:
    idx = SubsetIndex()

    with open(RAW / f"{subset}-images-with-rotation.csv", newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            rotation = (row.get("Rotation") or "").strip()
            if rotation in ("", "0", "0.0"):
                idx.upright.add(row["ImageID"])
            idx.license[row["ImageID"]] = row.get("License", "")
            idx.author[row["ImageID"]] = row.get("Author", "")

    with open(RAW / f"{subset}-annotations-bbox.csv", newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            image_id = row["ImageID"]
            idx.boxed_images.add(image_id)
            if row["LabelName"] != door_label:
                continue
            if row["IsGroupOf"] == "1" or row["IsDepiction"] == "1":
                # A box around a group of doors or a drawing of a door teaches the wrong thing.
                idx.excluded.add(image_id)
                continue
            box = oi_box_to_yolo(float(row["XMin"]), float(row["XMax"]), float(row["YMin"]), float(row["YMax"]))
            if box is not None:
                idx.door_boxes[image_id].append(box)

    with open(RAW / f"{subset}-annotations-human-imagelabels-boxable.csv", newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            if row["LabelName"] == door_label and row["Confidence"] == "1":
                idx.door_label_images.add(row["ImageID"])
    return idx


def select_images(idx: SubsetIndex, max_positive: int | None, rng: random.Random) -> tuple[list[str], list[str]]:
    positives = sorted(i for i in idx.door_boxes if i not in idx.excluded and i in idx.upright)
    if max_positive is not None and len(positives) > max_positive:
        positives = sorted(rng.sample(positives, max_positive))
    pool = sorted(
        i
        for i in idx.boxed_images
        if i in idx.upright and i not in idx.door_boxes and i not in idx.excluded and i not in idx.door_label_images
    )
    n_neg = min(len(pool), negatives_for(len(positives)))
    negatives = sorted(rng.sample(pool, n_neg))
    return positives, negatives


# --------------------------------------------------------------------------- image writing


def save_image(image_bytes: bytes, dest: Path) -> tuple[int, int]:
    from PIL import Image  # imported lazily so the box-math tests need no Pillow

    with Image.open(io.BytesIO(image_bytes)) as im:
        im = im.convert("RGB")
        im.thumbnail((MAX_SIDE, MAX_SIDE), Image.Resampling.LANCZOS)
        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp = dest.with_suffix(".tmp.jpg")
        # No EXIF is written, so no viewer or loader can rotate the image away from its boxes.
        im.save(tmp, "JPEG", quality=90, optimize=True)
        tmp.replace(dest)
        return im.size


def fetch_original(subset: str, image_id: str) -> Path:
    """Download the full-size original once into data/originals/ (a resumable cache)."""
    path = DATA / "originals" / subset / f"{image_id}.jpg"
    if not path.exists():
        payload = fetch_bytes(IMAGE_URL.format(subset=subset, image_id=image_id))
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".part")
        tmp.write_bytes(payload)
        tmp.replace(path)
    return path


def materialize(
    split: str, subset: str, image_id: str, boxes: list[tuple[float, float, float, float]], download_only: bool = False
) -> tuple[str, bool]:
    image_path = DATA / "images" / split / f"{image_id}.jpg"
    label_path = DATA / "labels" / split / f"{image_id}.txt"
    if image_path.exists() and label_path.exists():
        return image_id, True
    try:
        original = fetch_original(subset, image_id)
        if download_only:
            return image_id, True
        save_image(original.read_bytes(), image_path)
    except Exception as exc:
        print(f"  skip {subset}/{image_id}: {exc}", file=sys.stderr)
        return image_id, False
    label_path.parent.mkdir(parents=True, exist_ok=True)
    # Negatives get an empty label file: Ultralytics treats that as "background only".
    label_path.write_text("".join(yolo_label_line(0, b) + "\n" for b in boxes))
    return image_id, True


# --------------------------------------------------------------------------- main


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--max-train", type=int, default=None, help="cap on positive train images")
    ap.add_argument("--max-val", type=int, default=None, help="cap on positive val images")
    ap.add_argument("--workers", type=int, default=32)
    ap.add_argument("--count-only", action="store_true", help="print what would be downloaded and stop")
    ap.add_argument(
        "--download-only", action="store_true", help="only fetch the original JPEGs (no Pillow needed)"
    )
    args = ap.parse_args()

    RAW.mkdir(parents=True, exist_ok=True)
    print("Annotation CSVs:")
    names = {
        "classes": "oidv7-class-descriptions-boxable.csv",
        "test_boxes": "test-annotations-bbox.csv",
        "validation_boxes": "validation-annotations-bbox.csv",
        "test_labels": "test-annotations-human-imagelabels-boxable.csv",
        "validation_labels": "validation-annotations-human-imagelabels-boxable.csv",
        "test_images": "test-images-with-rotation.csv",
        "validation_images": "validation-images-with-rotation.csv",
    }
    for key, url in CSV_URLS.items():
        path = download(url, RAW / names[key])
        print(f"  {path.name:55s} {path.stat().st_size / 1e6:7.1f} MB")

    door_label = resolve_door_label(RAW / names["classes"])
    print(f"Door class: {door_label}")

    selection_file = DATA / "selection.json"
    rng = random.Random(SEED)
    selection: dict[str, dict[str, list[str]]] = {}
    if selection_file.exists():
        selection = json.loads(selection_file.read_text())
        print("Reusing data/selection.json")

    stats: dict[str, object] = {
        "source": "Open Images V7 (boxable annotations); test subset -> train, validation subset -> val",
        "door_label": door_label,
        "class_names": [CLASS_NAME],
        "max_side_px": MAX_SIDE,
        "negative_fraction_target": NEGATIVE_FRACTION,
        "splits": {},
    }
    jobs: list[tuple[str, str, str, list[tuple[float, float, float, float]]]] = []
    for split, subset in SPLITS.items():
        idx = index_subset(subset, door_label)
        if split not in selection:
            cap = args.max_train if split == "train" else args.max_val
            positives, negatives = select_images(idx, cap, rng)
            selection[split] = {"positives": positives, "negatives": negatives}
        positives = selection[split]["positives"]
        negatives = selection[split]["negatives"]
        n_boxes = sum(len(idx.door_boxes[i]) for i in positives)
        print(
            f"{split:5s} <- {subset:10s}: {len(idx.door_boxes)} images with door boxes, "
            f"{len(idx.excluded)} excluded (group/depiction), {len(positives)} positives kept "
            f"({n_boxes} boxes), {len(negatives)} negatives"
        )
        stats["splits"][split] = {  # type: ignore[index]
            "open_images_subset": subset,
            "positive_images": len(positives),
            "negative_images": len(negatives),
            "door_boxes": n_boxes,
        }
        jobs += [(split, subset, i, idx.door_boxes[i]) for i in positives]
        jobs += [(split, subset, i, []) for i in negatives]
        # attribution for CC BY 2.0 images
        attribution = DATA / f"attribution-{split}.csv"
        with open(attribution, "w", newline="", encoding="utf-8") as f:
            w = csv.writer(f)
            w.writerow(["ImageID", "License", "Author"])
            for i in positives + negatives:
                w.writerow([i, idx.license.get(i, ""), idx.author.get(i, "")])

    DATA.mkdir(parents=True, exist_ok=True)
    selection_file.write_text(json.dumps(selection))
    if args.count_only:
        print(json.dumps(stats, indent=2))
        return

    print(f"Downloading {len(jobs)} images with {args.workers} workers ...")
    ok = failed = 0
    failed_ids: dict[str, list[str]] = defaultdict(list)
    started = time.time()
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        futures = {pool.submit(materialize, *job, args.download_only): job for job in jobs}
        for n, fut in enumerate(as_completed(futures), 1):
            image_id, success = fut.result()
            if success:
                ok += 1
            else:
                failed += 1
                failed_ids[futures[fut][0]].append(image_id)
            if n % 250 == 0 or n == len(jobs):
                rate = n / max(1e-6, time.time() - started)
                print(f"  {n}/{len(jobs)}  ok={ok} failed={failed}  {rate:.1f} img/s", flush=True)

    if args.download_only:
        print("Originals downloaded; run again without --download-only to build images and labels.")
        return

    # Final counts come from what is actually on disk.
    for split in SPLITS:
        labels = sorted((DATA / "labels" / split).glob("*.txt"))
        n_pos = sum(1 for p in labels if p.stat().st_size > 0)
        n_box = sum(len(p.read_text().splitlines()) for p in labels)
        s = stats["splits"][split]  # type: ignore[index]
        s.update({"on_disk_images": len(labels), "on_disk_positive": n_pos, "on_disk_negative": len(labels) - n_pos,
                  "on_disk_boxes": n_box, "failed_downloads": len(failed_ids.get(split, []))})

    (DATA / "data.yaml").write_text(
        f"# generated by fetch_dataset.py\npath: {DATA}\ntrain: images/train\nval: images/val\nnames:\n  0: {CLASS_NAME}\n"
    )
    EXPORT.mkdir(exist_ok=True)
    (EXPORT / "dataset_stats.json").write_text(json.dumps(stats, indent=2) + "\n")
    print(json.dumps(stats, indent=2))
    print(f"Wrote {DATA / 'data.yaml'} and export/dataset_stats.json")


if __name__ == "__main__":
    main()
