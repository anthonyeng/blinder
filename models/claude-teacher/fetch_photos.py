"""Fetch ~1,600 diverse everyday scenes from Open Images (test + validation) for Claude to label.

Scene groups (homes, kitchens, bathrooms, offices, streets, shops/pharmacy shelves, public
transport, stairs/doors) are picked from Open Images' human-verified image-level labels, with a
quota per group and at least 3 everyday objects per photo. The download order interleaves the
groups, so a run that stops early (budget) still covers every kind of scene.

Excluded: every image in models/door-yolo/data (its train, val and originals: the door detector's
data and its evaluation set). The YOLOE / apple-detection evaluation sets are COCO val2017 and
LVIS val (different datasets), so they cannot overlap.

Uses the CSVs door-yolo already downloaded (models/door-yolo/data/raw, read-only) and the public
CVDF bucket. Only upright photos (Rotation 0), resized so the long side is <= 1024 px.

  ./models/claude-teacher/run.sh fetch_photos.py            # -> models/claude-teacher/data/photos/
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import random
import sys
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

from PIL import Image, ImageOps

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
DOOR = REPO / "models" / "door-yolo" / "data"
RAW = DOOR / "raw"
OUT = HERE / "data" / "photos"
IMAGE_URL = "https://open-images-dataset.s3.amazonaws.com/{subset}/{image_id}.jpg"
MAX_SIDE = 1024

GROUPS: dict[str, tuple[int, list[str]]] = {
    "kitchen": (220, ["Refrigerator", "Oven", "Gas stove", "Microwave oven", "Countertop", "Dishwasher", "Kitchen appliance", "Cutting board", "Coffeemaker", "Kettle", "Toaster", "Cupboard", "Spice rack"]),
    "bathroom": (180, ["Toilet", "Bathtub", "Shower", "Bathroom cabinet", "Towel", "Soap dispenser", "Toilet paper", "Bidet", "Hand dryer", "Bathroom accessory"]),
    "home": (260, ["Couch", "Bed", "Coffee table", "Television", "Remote control", "Fireplace", "Nightstand", "Chest of drawers", "Wardrobe", "Pillow", "Curtain", "Lamp", "Bookcase", "Window blind", "Loveseat", "Studio couch"]),
    "office": (200, ["Desk", "Computer monitor", "Computer keyboard", "Computer mouse", "Laptop", "Office supplies", "Printer", "Whiteboard", "Filing cabinet", "Stapler", "Ring binder", "Corded phone"]),
    "street": (260, ["Traffic light", "Traffic sign", "Stop sign", "Street light", "Parking meter", "Fire hydrant", "Waste container", "Bench", "Vehicle registration plate"]),
    "shop": (180, ["Convenience store", "Shelf", "Cart", "Personal care", "Cosmetics", "Medical equipment", "Plastic bag", "Billboard"]),
    "transport": (160, ["Bus", "Train", "Taxi", "Seat belt", "Van", "Bicycle", "Wheelchair"]),
    "navigation": (140, ["Stairs", "Door", "Door handle", "Ladder", "Porch", "Light switch", "Power plugs and sockets", "Crutch"]),
}
EVERYDAY_EXTRA = [
    "Person", "Chair", "Table", "Window", "Bottle", "Mug", "Coffee cup", "Book", "Mobile phone", "Clock", "Wall clock",
    "Picture frame", "Handbag", "Backpack", "Car", "Sink", "Tap", "Mirror", "Houseplant", "Flowerpot", "Box", "Building",
    "Poster", "Umbrella", "Suitcase", "Plate", "Bowl", "Drawer", "Cabinetry", "Shelf", "Stool", "Tin can", "Kitchenware",
    "Wine glass", "Vase", "Glasses", "Telephone", "Tablet computer", "Calculator", "Scissors", "Pen", "Toothbrush",
]


def door_yolo_ids() -> set[str]:
    ids: set[str] = set()
    for sub in ("images", "originals", "labels"):
        for p in (DOOR / sub).rglob("*"):
            if p.is_file():
                ids.add(p.stem)
    return ids


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--total-scale", type=float, default=1.0, help="multiply every group quota")
    ap.add_argument("--workers", type=int, default=16)
    ap.add_argument("--seed", type=int, default=0)
    args = ap.parse_args()

    names = {}
    with open(RAW / "oidv7-class-descriptions-boxable.csv", newline="", encoding="utf-8") as f:
        for row in csv.reader(f):
            if len(row) == 2:
                names[row[0]] = row[1]
    mid = {v: k for k, v in names.items()}
    for g, (_, cls) in GROUPS.items():
        missing = [c for c in cls if c not in mid]
        if missing:
            print(f"warning: {g}: unknown classes {missing}", file=sys.stderr)
    everyday = {mid[c] for _, cls in GROUPS.values() for c in cls if c in mid} | {mid[c] for c in EVERYDAY_EXTRA if c in mid}

    exclude = door_yolo_ids()
    print(f"excluding {len(exclude)} door-yolo image ids")

    meta: dict[str, dict[str, str]] = {}
    for subset in ("test", "validation"):
        with open(RAW / f"{subset}-images-with-rotation.csv", newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                if (row.get("Rotation") or "").strip() in ("", "0", "0.0") and row["ImageID"] not in exclude:
                    meta[row["ImageID"]] = {"subset": subset, "license": row["License"], "author": row["Author"], "landing": row["OriginalLandingURL"], "title": row["Title"]}

    positives: dict[str, set[str]] = {}
    for subset in ("test", "validation"):
        with open(RAW / f"{subset}-annotations-human-imagelabels-boxable.csv", newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                if row["Confidence"] == "1" and row["ImageID"] in meta:
                    positives.setdefault(row["ImageID"], set()).add(row["LabelName"])

    rng = random.Random(args.seed)
    taken: set[str] = set()
    picks: dict[str, list[str]] = {}
    for g, (quota, cls) in GROUPS.items():
        anchors = {mid[c] for c in cls if c in mid}
        pool = [i for i, labels in positives.items() if labels & anchors and len(labels & everyday) >= 3 and i not in taken]
        pool.sort()
        rng.shuffle(pool)
        n = round(quota * args.total_scale)
        picks[g] = pool[:n]
        taken.update(picks[g])
        print(f"{g:<11} pool {len(pool):>6}  picked {len(picks[g])}")

    order: list[tuple[str, str]] = []  # round-robin over groups
    for k in range(max(len(v) for v in picks.values())):
        for g, ids in picks.items():
            if k < len(ids):
                order.append((g, ids[k]))

    OUT.mkdir(parents=True, exist_ok=True)

    def fetch(item: tuple[int, str, str]) -> tuple[str, str | None]:
        rank, g, image_id = item
        dest = OUT / f"{rank:04d}_{image_id}.jpg"
        if dest.is_file():
            return image_id, None
        url = IMAGE_URL.format(subset=meta[image_id]["subset"], image_id=image_id)
        last = ""
        for _ in range(4):
            try:
                with urllib.request.urlopen(url, timeout=60) as r:
                    data = r.read()
                with Image.open(io.BytesIO(data)) as im:
                    im = ImageOps.exif_transpose(im).convert("RGB")
                    im.thumbnail((MAX_SIDE, MAX_SIDE), Image.Resampling.LANCZOS)
                    tmp = dest.with_suffix(".part")
                    im.save(tmp, format="JPEG", quality=90)
                    tmp.replace(dest)
                return image_id, None
            except urllib.error.HTTPError as exc:
                if exc.code in (403, 404):
                    return image_id, f"HTTP {exc.code}"
                last = str(exc)
            except OSError as exc:
                last = str(exc)
        return image_id, last or "failed"

    items = [(rank, g, i) for rank, (g, i) in enumerate(order)]
    failed = {}
    with ThreadPoolExecutor(args.workers) as pool:
        futs = [pool.submit(fetch, it) for it in items]
        for n, fut in enumerate(as_completed(futs), 1):
            image_id, err = fut.result()
            if err:
                failed[image_id] = err
            if n % 100 == 0:
                print(f"  {n}/{len(items)} ({len(failed)} failed)")
    selection = [
        {"rank": rank, "file": f"{rank:04d}_{i}.jpg", "image_id": i, "group": g, **meta[i]}
        for rank, g, i in items
        if i not in failed
    ]
    (HERE / "data" / "photos_selection.json").write_text(json.dumps(selection, indent=1))
    print(f"done: {len(selection)} photos in {OUT}, {len(failed)} failed; attribution in data/photos_selection.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
