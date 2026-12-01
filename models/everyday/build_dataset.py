"""Build the Everyday detection dataset (80 classes, YOLO format) from two ready-made, human-labelled sets.

    Open Images V7 boxes (Google; annotations CC BY 4.0, images CC BY 2.0)
        the "test" and "validation" subsets only (their box CSVs are ~100 MB; the train CSV is ~2 GB).
        Same annotations as the Hugging Face mirror finedet/openimages; images are fetched one by one from
        the CVDF bucket because the HF parquet stores them in 100-image row groups (~29 MB per read).
    LVIS v1 (Facebook AI Research; annotations CC BY 4.0, COCO 2017 images under the Flickr terms)
        for wallet and key (Open Images has no boxes for them) and earbuds. Same annotations as the
        Hugging Face mirror finedet/lvis; images come from images.cocodataset.org by file name.

Splits (by image, fixed seed, never mixed):
    train / val / test   Open Images images hashed 75 / 10 / 15; LVIS-train images 85 / 15 to train / val
    test_lvis            LVIS v1 *validation* images (COCO val2017, already on disk) holding a wallet, key,
                         earphone, headset or statue: a second held-out test from a different source,
                         scored only on the classes it was picked for (LVIS labels are not exhaustive).

Resumable: images already on disk are skipped; the selection is stored in data/selection.json.

    uv run --project ../door-yolo --with ijson python build_dataset.py select
    uv run --project ../door-yolo --with ijson python build_dataset.py download --workers 48
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import random
import shutil
import sys
import time
import urllib.error
import urllib.request
import zipfile
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

from classes import CLASSES, LVIS_EXTRA_SEEDS, LVIS_SOURCED, NAMES

HERE = Path(__file__).resolve().parent
DATA = HERE / "data"
RAW = DATA / "raw"
DOOR_RAW = HERE.parent / "door-yolo" / "data" / "raw"
APPLE_DATA = HERE.parent / "apple-detection" / "data"
SELECTION = DATA / "selection.json"
MAX_SIDE = 640
SEED = 11
OI_TARGET = 200  # images per class from Open Images (a class can get more through co-occurrence)
LVIS_TARGET = 250  # images per LVIS seed category from LVIS train
OI_URL = "https://open-images-dataset.s3.amazonaws.com/{subset}/{image_id}.jpg"
CID = {n: i for i, n in enumerate(NAMES)}


def raw(name: str) -> Path:
    for d in (RAW, DOOR_RAW):
        if (d / name).exists():
            return d / name
    raise SystemExit(f"missing {name}")


def clip01(v: float) -> float:
    return min(1.0, max(0.0, v))


def iou(a, b) -> float:  # boxes as normalized x1, y1, x2, y2
    iw = max(0.0, min(a[2], b[2]) - max(a[0], b[0]))
    ih = max(0.0, min(a[3], b[3]) - max(a[1], b[1]))
    inter = iw * ih
    u = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / u if u > 0 else 0.0


def add_box(boxes: list, cls: int, box) -> None:
    """Skip a same-class box that duplicates one already there (Open Images sometimes boxes the same
    person as both 'Person' and 'Man')."""
    x1, y1, x2, y2 = box
    if x2 - x1 < 2e-3 or y2 - y1 < 2e-3:
        return
    if any(c == cls and iou(b, box) > 0.8 for c, b in boxes):
        return
    boxes.append((cls, box))


def bucket(image_id: str) -> float:
    return int(hashlib.md5(f"{SEED}:{image_id}".encode()).hexdigest()[:8], 16) / 0xFFFFFFFF


# --------------------------------------------------------------------------- Open Images


def oi_index() -> dict[str, dict]:
    """image key -> {subset, id, boxes: [(cls, (x1,y1,x2,y2))]} for every upright test/val image with our classes."""
    mid_to_cls: dict[str, int] = {}
    with open(raw("oidv7-class-descriptions-boxable.csv"), newline="", encoding="utf-8") as f:
        name_to_mid = {row[1]: row[0] for row in csv.reader(f) if len(row) >= 2}
    for label, (oi_names, _, _) in CLASSES.items():
        for n in oi_names:
            if n not in name_to_mid:
                raise SystemExit(f"Open Images has no class {n!r}")
            mid_to_cls[name_to_mid[n]] = CID[label]

    images: dict[str, dict] = {}
    for subset in ("test", "validation"):
        upright, lic = set(), {}
        with open(raw(f"{subset}-images-with-rotation.csv"), newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                if (row.get("Rotation") or "").strip() in ("", "0", "0.0"):
                    upright.add(row["ImageID"])
                lic[row["ImageID"]] = (row.get("License", ""), row.get("Author", ""), row.get("OriginalURL", ""))
        with open(raw(f"{subset}-annotations-bbox.csv"), newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                cls = mid_to_cls.get(row["LabelName"])
                if cls is None or row["ImageID"] not in upright or row["IsDepiction"] == "1":
                    continue
                key = f"oi_{row['ImageID']}"
                rec = images.setdefault(key, {"src": "oi", "subset": subset, "id": row["ImageID"], "boxes": [],
                                              "license": lic.get(row["ImageID"])})
                x1, x2 = sorted((clip01(float(row["XMin"])), clip01(float(row["XMax"]))))
                y1, y2 = sorted((clip01(float(row["YMin"])), clip01(float(row["YMax"]))))
                add_box(rec["boxes"], cls, (x1, y1, x2, y2))
        print(f"open images {subset}: {len(images)} images so far", flush=True)
    return images


def greedy(images: dict[str, dict], target: int, rng: random.Random) -> list[str]:
    """Rarest class first, add random images holding it until the class has `target` images."""
    by_cls: dict[int, list[str]] = defaultdict(list)
    for k, rec in images.items():
        for c in {c for c, _ in rec["boxes"]}:
            by_cls[c].append(k)
    have: dict[int, int] = defaultdict(int)
    chosen: list[str] = []
    picked: set[str] = set()
    for c in sorted(by_cls, key=lambda c: len(by_cls[c])):
        pool = sorted(by_cls[c])
        rng.shuffle(pool)
        for k in pool:
            if have[c] >= target:
                break
            if k in picked:
                continue
            picked.add(k)
            chosen.append(k)
            for cc in {cc for cc, _ in images[k]["boxes"]}:
                have[cc] += 1
    return chosen


# --------------------------------------------------------------------------- LVIS


def lvis_cat_map(categories: list[dict]) -> tuple[dict[int, int], dict[str, int]]:
    by_name = {c["name"]: c["id"] for c in categories}
    cat_to_cls: dict[int, int] = {}
    for label, (_, lvis_names, _) in CLASSES.items():
        for n in lvis_names:
            if n in by_name:
                cat_to_cls[by_name[n]] = CID[label]
    return cat_to_cls, by_name


def lvis_records(images: list[dict], anns, categories: list[dict], seeds: list[str], per_seed: int | None,
                 rng: random.Random, src: str) -> dict[str, dict]:
    cat_to_cls, by_name = lvis_cat_map(categories)
    seed_ids = {by_name[s] for s in seeds}
    img = {i["id"]: i for i in images}
    boxes: dict[int, list] = defaultdict(list)
    seed_imgs: dict[int, set[int]] = defaultdict(set)
    for a in anns:
        cid = a["category_id"]
        if cid in seed_ids:
            seed_imgs[cid].add(a["image_id"])
        cls = cat_to_cls.get(cid)
        if cls is None:
            continue
        i = img[a["image_id"]]
        x, y, w, h = (float(v) for v in a["bbox"])
        W, H = i["width"], i["height"]
        boxes[a["image_id"]].append((cls, (clip01(x / W), clip01(y / H), clip01((x + w) / W), clip01((y + h) / H))))
    keep: set[int] = set()
    for cid, ids in seed_imgs.items():
        ids = sorted(ids)
        rng.shuffle(ids)
        keep.update(ids[:per_seed] if per_seed else ids)
    out = {}
    for iid in sorted(keep):
        i = img[iid]
        fname = i["coco_url"].rsplit("/", 1)[-1]
        rec = {"src": src, "id": fname[:-4], "url": i["coco_url"], "boxes": []}
        for cls, box in boxes[iid]:
            add_box(rec["boxes"], cls, box)
        rec["seed_classes"] = sorted({NAMES[c] for c, _ in rec["boxes"]})
        out[f"{src}_{fname[:-4]}"] = rec
    return out


def lvis_train(rng: random.Random) -> dict[str, dict]:
    import ijson  # streamed: the train JSON is ~1.1 GB unzipped

    zpath = RAW / "lvis_v1_train.json.zip"
    cats = json.loads((APPLE_DATA / "lvis_v1_val.json").read_text())["categories"]  # same 1,203 categories
    cat_to_cls, by_name = lvis_cat_map(cats)
    with zipfile.ZipFile(zpath) as z, z.open("lvis_v1_train.json") as f:
        anns = [{"image_id": a["image_id"], "category_id": a["category_id"], "bbox": [float(v) for v in a["bbox"]]}
                for a in ijson.items(f, "annotations.item") if a["category_id"] in cat_to_cls]
    with zipfile.ZipFile(zpath) as z, z.open("lvis_v1_train.json") as f:
        images = [{"id": i["id"], "width": i["width"], "height": i["height"], "coco_url": i["coco_url"]}
                  for i in ijson.items(f, "images.item")]
    return lvis_records(images, anns, cats, LVIS_SOURCED + LVIS_EXTRA_SEEDS, LVIS_TARGET, rng, "lvis")


def lvis_val(rng: random.Random) -> dict[str, dict]:
    d = json.loads((APPLE_DATA / "lvis_v1_val.json").read_text())
    return lvis_records(d["images"], d["annotations"], d["categories"],
                        LVIS_SOURCED + LVIS_EXTRA_SEEDS + ["statue_(sculpture)", "cellular_telephone"],
                        None, rng, "lvisval")


# --------------------------------------------------------------------------- selection


def select() -> None:
    rng = random.Random(SEED)
    oi = oi_index()
    chosen = greedy(oi, OI_TARGET, rng)
    sel: dict[str, dict] = {}
    for k in chosen:
        rec = oi[k]
        b = bucket(rec["id"])
        rec["split"] = "train" if b < 0.75 else ("val" if b < 0.85 else "test")
        sel[k] = rec
    lt = lvis_train(rng)
    for k, rec in lt.items():
        rec["split"] = "train" if bucket(rec["id"]) < 0.85 else "val"
        sel[k] = rec
    lv = lvis_val(rng)
    for k, rec in lv.items():
        rec["split"] = "test_lvis"
        sel[k] = rec
    SELECTION.write_text(json.dumps(sel))
    counts: dict[str, dict[str, int]] = defaultdict(lambda: defaultdict(int))
    for rec in sel.values():
        for c in {NAMES[c] for c, _ in rec["boxes"]}:
            counts[c][rec["split"]] += 1
    for n in NAMES:
        print(f"{n:18s} " + " ".join(f"{s}={counts[n][s]}" for s in ("train", "val", "test", "test_lvis")))
    per_split = defaultdict(int)
    for rec in sel.values():
        per_split[rec["split"]] += 1
    print(dict(per_split), "images in total:", len(sel))


# --------------------------------------------------------------------------- download


def fetch(url: str, retries: int = 6) -> bytes:
    for attempt in range(retries):
        try:
            with urllib.request.urlopen(url, timeout=60) as r:
                return r.read()
        except urllib.error.HTTPError as exc:
            if exc.code in (403, 404):
                raise
            time.sleep(min(30, 2**attempt))
        except OSError:
            time.sleep(min(30, 2**attempt))
    raise RuntimeError(f"giving up on {url}")


def save(key: str, rec: dict) -> str:
    from PIL import Image

    split = rec["split"]
    img_path = DATA / "images" / split / f"{key}.jpg"
    lbl_path = DATA / "labels" / split / f"{key}.txt"
    if img_path.exists() and lbl_path.exists():
        return "skip"
    if rec["src"] == "oi":
        data = fetch(OI_URL.format(subset=rec["subset"], image_id=rec["id"]))
        im = Image.open(io.BytesIO(data))
    elif rec["src"] == "lvisval" and (APPLE_DATA / "val2017" / f"{rec['id']}.jpg").exists():
        im = Image.open(APPLE_DATA / "val2017" / f"{rec['id']}.jpg")
    else:
        im = Image.open(io.BytesIO(fetch(rec["url"])))
    im = im.convert("RGB")
    s = MAX_SIDE / max(im.size)
    if s < 1:
        im = im.resize((round(im.width * s), round(im.height * s)), Image.Resampling.LANCZOS)
    img_path.parent.mkdir(parents=True, exist_ok=True)
    lbl_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = img_path.with_suffix(".part")
    im.save(tmp, "JPEG", quality=88)
    tmp.replace(img_path)
    lines = [f"{c} {(x1 + x2) / 2:.6f} {(y1 + y2) / 2:.6f} {x2 - x1:.6f} {y2 - y1:.6f}" for c, (x1, y1, x2, y2) in rec["boxes"]]
    lbl_path.write_text("\n".join(lines) + ("\n" if lines else ""))
    return "ok"


def free_gb() -> float:
    return shutil.disk_usage("/System/Volumes/Data").free / 1e9


def download(workers: int, min_free: float) -> None:
    sel: dict[str, dict] = json.loads(SELECTION.read_text())
    # round-robin over classes (rarest first) so a partial download is still balanced
    by_cls: dict[int, list[str]] = defaultdict(list)
    for k, rec in sel.items():
        cs = sorted({c for c, _ in rec["boxes"]}, key=lambda c: c)
        by_cls[cs[0] if cs else 0].append(k)
    order, seen = [], set()
    queues = sorted(by_cls.values(), key=len)
    while any(queues):
        for q in queues:
            if q:
                k = q.pop(0)
                if k not in seen:
                    seen.add(k)
                    order.append(k)
    lvis_first = [k for k in order if not k.startswith("oi_")] + [k for k in order if k.startswith("oi_")]
    done = failed = 0
    t0 = time.time()
    with ThreadPoolExecutor(workers) as ex:
        futs = {}
        it = iter(lvis_first)
        def submit_more(n: int) -> None:
            for _ in range(n):
                k = next(it, None)
                if k is None:
                    return
                futs[ex.submit(save, k, sel[k])] = k
        submit_more(workers * 4)
        while futs:
            for fut in as_completed(list(futs)):
                k = futs.pop(fut)
                try:
                    fut.result()
                    done += 1
                except Exception as exc:  # noqa: BLE001
                    failed += 1
                    print(f"  failed {k}: {exc}", file=sys.stderr)
                if (done + failed) % 250 == 0:
                    print(f"{done + failed}/{len(sel)} done ({failed} failed) {time.time() - t0:.0f}s, "
                          f"free {free_gb():.1f} GB", flush=True)
                    if free_gb() < min_free:
                        print("disk nearly full: stopping downloads", flush=True)
                        it = iter(())
                submit_more(1)
                break
    write_meta(sel)
    print(f"finished: {done} ok, {failed} failed, {time.time() - t0:.0f}s")


def write_meta(sel: dict[str, dict]) -> None:
    splits = ["train", "val", "test", "test_lvis"]
    yaml = [f"path: {DATA}"] + [f"{s}: images/{s}" for s in splits] + ["names:"] + [f"  {i}: {n}" for i, n in enumerate(NAMES)]
    (DATA / "data.yaml").write_text("\n".join(yaml) + "\n")
    with open(DATA / "attribution.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["file", "source", "split", "license", "author", "original_url"])
        for k, rec in sel.items():
            if not (DATA / "images" / rec["split"] / f"{k}.jpg").exists():
                continue
            lic = rec.get("license") or ["", "", rec.get("url", "")]
            src = "Open Images V7 " + rec.get("subset", "") if rec["src"] == "oi" else "LVIS v1 / COCO 2017"
            w.writerow([f"{k}.jpg", src, rec["split"], *lic])


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["select", "download", "meta"])
    ap.add_argument("--workers", type=int, default=48)
    ap.add_argument("--min-free", type=float, default=3.0)
    a = ap.parse_args()
    if a.cmd == "select":
        select()
    elif a.cmd == "download":
        download(a.workers, a.min_free)
    else:
        write_meta(json.loads(SELECTION.read_text()))


if __name__ == "__main__":
    main()
