"""YOLO11 vs Apple's YOLOv3 for the iPhone's item detector, measured the way the phone runs them.

    # 1. export YOLO11 n/s/m to Core ML (ultralytics + torch 2.7 + coremltools 9: the door-yolo env;
    #    the 8-bit k-means palettization also needs scikit-learn, added only for this run)
    uv run --project ../door-yolo --no-sync --with scikit-learn python compare_yolo11.py export
    # 2. download the COCO val2017 annotations, darknet's 5k hold-out list and the images (data/, gitignored)
    uv run python compare_yolo11.py fetch
    # 3. benchmark every candidate + export/YOLOv3.mlmodel  -> export/yolo11_vs_yolov3.json
    uv run --with pycocotools python compare_yolo11.py bench --pick
    #    (--pick copies the winner to export/YOLO11.mlpackage)

Exports: imgsz 640, nms=True (a Core ML pipeline ending in Apple's NonMaximumSuppression layer, so
Vision returns VNRecognizedObjectObservation labelled with the COCO names), fp16 (half=True) and
8-bit k-means palettized weights (int8=True) for each size. They land in weights/yolo11/ (gitignored);
the .pt files come from github.com/ultralytics/assets/releases/tag/v8.3.0 into models/weights/yolo/.

Test images. YOLO11 was trained on COCO train2017, so all of val2017 is unseen by it. Apple's
YOLOv3 is pjreddie's darknet model, trained on darknet's "trainvalno5k" = all of COCO 2014
train+val except a 5,000-image hold-out list ("5k.part"), and only 643 of the 5,000 val2017 images
are on that list: the other 87 % were YOLOv3 TRAINING images. So two sets are scored:
  - "holdout" (the headline): the 643 val2017 images in darknet's 5k list, unseen by BOTH models;
  - "random500": a fixed random sample of 500 val2017 images (seed 0); 64 of them are in the hold-out,
    the rest were in YOLOv3's training data, so YOLOv3's numbers there are inflated (kept to show it).
The 5k list is the copy in github.com/NVlabs/DIODE (pjreddie.com no longer serves it); two other
public copies on GitHub are byte-for-byte the same list of 5,000 images.

Benchmark, identical for every model, through Core ML with the Neural Engine allowed:
  - each image stretched to the model's input size, like Vision's `.scaleFill` on the phone;
    boxes come back normalised to that stretched frame, so they map straight back to the photo;
  - iouThreshold 0.45 (the app's value);
  - mAP@0.5 and mAP@0.5:0.95 by pycocotools' COCOeval, twice: at confidenceThreshold 0.001 (the
    standard way, comparable to published numbers) and at 0.4 (what the phone actually reports);
  - precision and recall at confidence 0.4: COCOeval's own matching at IoU 0.5 (crowd regions
    ignored), TP / (TP + FP) and TP / ground-truth objects;
  - ms per image: mean MLModel.predict() time at confidence 0.4 over all the images after 10 warm-up
    images (resizing excluded, image -> pixel buffer conversion included), on this Mac.
Apple's YOLOv3 keeps darknet/VOC names for six classes; they are mapped to the COCO names first.
"""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import random
import re
import shutil
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
DATA = HERE / "data"
IMAGES = DATA / "val2017"
ANNOTATIONS = DATA / "instances_val2017.json"
HOLDOUT_LIST = DATA / "darknet" / "5k.txt"
PT_DIR = HERE.parent / "weights" / "yolo"
CANDIDATES = HERE / "weights" / "yolo11"
EXPORT = HERE / "export"
OUT = EXPORT / "yolo11_vs_yolov3.json"
CHOSEN = EXPORT / "YOLO11.mlpackage"

N_IMAGES, SEED = 500, 0
PHONE_CONF, LOW_CONF, IOU = 0.4, 0.001, 0.45
MAX_MS, MAX_MB = 25.0, 45.0

ANNOTATIONS_ZIP = "http://images.cocodataset.org/annotations/annotations_trainval2017.zip"
IMAGE_URL = "http://images.cocodataset.org/val2017/{}"
HOLDOUT_URL = "https://raw.githubusercontent.com/NVlabs/DIODE/yolo/models/yolo/5k.txt"

DARKNET_TO_COCO = {
    "motorbike": "motorcycle", "sofa": "couch", "tvmonitor": "tv", "diningtable": "dining table",
    "pottedplant": "potted plant", "aeroplane": "airplane",
}


# --------------------------------------------------------------------------- export
def export() -> None:
    from ultralytics import YOLO

    CANDIDATES.mkdir(parents=True, exist_ok=True)
    for size in "nsm":
        for precision, flags in (("fp16", {"half": True}), ("int8", {"int8": True})):
            target = CANDIDATES / f"yolo11{size}-{precision}.mlpackage"
            if target.exists():
                print("exists", target.name)
                continue
            pt = PT_DIR / f"yolo11{size}.pt"
            made = Path(YOLO(str(pt)).export(format="coreml", nms=True, imgsz=640, **flags))
            shutil.move(str(made), target)
            print("exported", target.name, f"{size_mb(target):.1f} MB")


# --------------------------------------------------------------------------- fetch
def fetch() -> None:
    DATA.mkdir(exist_ok=True)
    if not ANNOTATIONS.exists():
        # the zip is 241 MB (mostly train annotations): read only the val member, by HTTP ranges
        import zipfile

        with zipfile.ZipFile(io.BufferedReader(_HTTPFile(ANNOTATIONS_ZIP), buffer_size=8 << 20)) as z:
            ANNOTATIONS.write_bytes(z.read("annotations/instances_val2017.json"))
    if not HOLDOUT_LIST.exists():
        HOLDOUT_LIST.parent.mkdir(exist_ok=True)
        urllib.request.urlretrieve(HOLDOUT_URL, HOLDOUT_LIST)
    IMAGES.mkdir(exist_ok=True)
    sets = image_sets(json.loads(ANNOTATIONS.read_text()))
    files = sorted({img["file_name"] for imgs in sets.values() for img in imgs})

    def get(name: str) -> None:
        dst = IMAGES / name
        for attempt in range(4):  # images.cocodataset.org drops a connection now and then
            if dst.exists():
                return
            try:
                with urllib.request.urlopen(IMAGE_URL.format(name), timeout=60) as r:
                    data = r.read()
                dst.write_bytes(data)
            except OSError:
                if attempt == 3:
                    raise

    with ThreadPoolExecutor(16) as pool:
        list(pool.map(get, files))
    print(f"{len(files)} images in {IMAGES}")


class _HTTPFile(io.RawIOBase):
    def __init__(self, url: str) -> None:
        self.url, self.pos = url, 0
        self.size = int(urllib.request.urlopen(urllib.request.Request(url, method="HEAD")).headers["Content-Length"])

    def readable(self) -> bool:
        return True

    def seekable(self) -> bool:
        return True

    def tell(self) -> int:
        return self.pos

    def seek(self, off: int, whence: int = 0) -> int:
        self.pos = {0: off, 1: self.pos + off, 2: self.size + off}[whence]
        return self.pos

    def readinto(self, b) -> int:  # type: ignore[no-untyped-def]
        n = min(len(b), self.size - self.pos)
        if n <= 0:
            return 0
        req = urllib.request.Request(self.url, headers={"Range": f"bytes={self.pos}-{self.pos + n - 1}"})
        data = urllib.request.urlopen(req).read()
        b[: len(data)] = data
        self.pos += len(data)
        return len(data)


def image_sets(coco: dict) -> dict[str, list[dict]]:
    images = sorted(coco["images"], key=lambda i: i["id"])
    darknet_5k = {int(m) for m in re.findall(r"COCO_val2014_(\d+)", HOLDOUT_LIST.read_text())}
    if len(darknet_5k) != 5000:
        raise SystemExit(f"{HOLDOUT_LIST} should list 5000 images, it lists {len(darknet_5k)}")
    return {
        "holdout": [i for i in images if i["id"] in darknet_5k],
        "random500": sorted(random.Random(SEED).sample(images, N_IMAGES), key=lambda i: i["id"]),
    }


# --------------------------------------------------------------------------- bench
def size_mb(path: Path) -> float:
    files = [path] if path.is_file() else [p for p in path.rglob("*") if p.is_file()]
    return sum(p.stat().st_size for p in files) / 1e6


def describe(model) -> dict:  # type: ignore[no-untyped-def]
    """Input, outputs, NMS settings and class labels of a detector pipeline."""
    spec = model.get_spec()
    image = next(i for i in spec.description.input if i.type.WhichOneof("Type") == "imageType")
    nms = None
    if spec.WhichOneof("Type") == "pipeline":
        for sub in spec.pipeline.models:
            if sub.WhichOneof("Type") == "nonMaximumSuppression":
                nms = sub.nonMaximumSuppression
    if nms is None:
        raise SystemExit("no NonMaximumSuppression layer: not a Vision object detector")
    optional = {i.name: i.type.isOptional for i in spec.description.input}
    return {
        "spec_type": spec.WhichOneof("Type"),
        "spec_version": spec.specificationVersion,
        "pipeline_stages": [m.WhichOneof("Type") for m in spec.pipeline.models],
        "image_input": {"name": image.name, "width": image.type.imageType.width,
                        "height": image.type.imageType.height,
                        "color_space": spec.description.input[0].type.imageType.ColorSpace.Name(
                            image.type.imageType.colorSpace)},
        "inputs": {i.name: i.type.WhichOneof("Type") for i in spec.description.input},
        "inputs_optional": optional,
        "outputs": {o.name: o.type.WhichOneof("Type") for o in spec.description.output},
        "nms": {"default_iou_threshold": round(nms.iouThreshold, 4),
                "default_confidence_threshold": round(nms.confidenceThreshold, 4),
                "per_class_suppression": nms.pickTop.perClass,
                "iou_threshold_input": nms.iouThresholdInputFeatureName,
                "confidence_threshold_input": nms.confidenceThresholdInputFeatureName},
        "labels": list(nms.stringClassLabels.vector),
    }


def run(model, info: dict, coco, images: list[dict], cat_of: dict[str, int], conf: float,  # type: ignore[no-untyped-def]
        timed: bool) -> tuple[list[dict], list[float]]:
    import numpy as np
    from PIL import Image

    w_in, h_in = info["image_input"]["width"], info["image_input"]["height"]
    names = info["labels"]
    has_conf_input = "confidenceThreshold" in info["inputs"]
    dets, times = [], []
    for k, img in enumerate(images):
        photo = Image.open(IMAGES / img["file_name"]).convert("RGB")
        W, H = photo.size
        feed = {info["image_input"]["name"]: photo.resize((w_in, h_in), Image.BILINEAR)}  # .scaleFill
        if has_conf_input:
            feed |= {"iouThreshold": IOU, "confidenceThreshold": conf}
        t0 = time.perf_counter()
        out = model.predict(feed)
        dt = (time.perf_counter() - t0) * 1000
        if timed and k >= 10:
            times.append(dt)
        scores, coords = np.asarray(out["confidence"]), np.asarray(out["coordinates"])
        for row, (cx, cy, w, h) in zip(scores, coords, strict=True):
            j = int(np.argmax(row))
            if float(row[j]) < conf:
                continue
            dets.append({"image_id": img["id"], "category_id": cat_of[names[j]],
                         "bbox": [float((cx - w / 2) * W), float((cy - h / 2) * H), float(w * W), float(h * H)],
                         "score": float(row[j])})
    return dets, times


def evaluate(coco, image_ids: list[int], dets: list[dict]) -> dict:  # type: ignore[no-untyped-def]
    from pycocotools.cocoeval import COCOeval

    if not dets:
        return {"map50": 0.0, "map50_95": 0.0, "precision": 0.0, "recall": 0.0, "detections": 0}
    with contextlib.redirect_stdout(io.StringIO()):
        res = coco.loadRes(dets)
        ev = COCOeval(coco, res, "bbox")
        ev.params.imgIds = image_ids
        ev.evaluate()
        ev.accumulate()
        ev.summarize()
    # precision / recall of everything the model reported, matched by COCOeval at IoU 0.5
    tp = fp = n_gt = 0
    area_all, max_dets = ev.params.areaRng[0], ev.params.maxDets[-1]
    for e in ev.evalImgs:
        if e is None or e["aRng"] != area_all or e["maxDet"] != max_dets:
            continue
        matched, ignored = e["dtMatches"][0] > 0, e["dtIgnore"][0].astype(bool)
        tp += int((matched & ~ignored).sum())
        fp += int((~matched & ~ignored).sum())
        n_gt += int((~e["gtIgnore"].astype(bool)).sum())
    return {"map50": round(float(ev.stats[1]), 4), "map50_95": round(float(ev.stats[0]), 4),
            "precision": round(tp / max(1, tp + fp), 4), "recall": round(tp / max(1, n_gt), 4),
            "tp": tp, "fp": fp, "gt_objects": n_gt, "detections": len(dets)}


def selftest(coco, images: list[dict]) -> None:  # type: ignore[no-untyped-def]
    """Ground truth fed back as detections must score 1.0 everywhere: checks the evaluation code."""
    ids = [i["id"] for i in images]
    dets = [{"image_id": a["image_id"], "category_id": a["category_id"], "bbox": a["bbox"], "score": 1.0}
            for a in coco.loadAnns(coco.getAnnIds(imgIds=ids, iscrowd=False))]
    r = evaluate(coco, ids, dets)
    assert r["map50"] > 0.99 and r["map50_95"] > 0.99 and r["precision"] == 1 and r["recall"] == 1, r
    print("selftest ok", r)


def bench(pick: bool) -> None:
    import coremltools as ct
    from pycocotools.coco import COCO

    with contextlib.redirect_stdout(io.StringIO()):
        coco = COCO(str(ANNOTATIONS))
    sets = image_sets(coco.dataset)
    images = sorted({i["id"]: i for imgs in sets.values() for i in imgs}.values(), key=lambda i: i["id"])
    missing = [i["file_name"] for i in images if not (IMAGES / i["file_name"]).exists()]
    if missing:
        raise SystemExit(f"{len(missing)} images missing: run `compare_yolo11.py fetch` first")
    set_ids = {name: [i["id"] for i in imgs] for name, imgs in sets.items()}
    for imgs in sets.values():
        selftest(coco, imgs)
    coco_id = {c["name"]: c["id"] for c in coco.dataset["categories"]}

    models = {"YOLOv3 int8 (Apple, current)": EXPORT / "YOLOv3.mlmodel"}
    models |= {p.stem: p for p in sorted(CANDIDATES.glob("*.mlpackage"))}
    results = []
    for name, path in models.items():
        model = ct.models.MLModel(str(path), compute_units=ct.ComputeUnit.ALL)
        info = describe(model)
        cat_of = {n: coco_id[DARKNET_TO_COCO.get(n, n)] for n in info["labels"]}  # KeyError = unmapped name
        low, _ = run(model, info, coco, images, cat_of, LOW_CONF, timed=False)
        phone, times = run(model, info, coco, images, cat_of, PHONE_CONF, timed=True)
        row = {
            "model": name, "file": str(path.relative_to(HERE)), "size_mb": round(size_mb(path), 1),
            "input": f'{info["image_input"]["width"]}x{info["image_input"]["height"]}',
            "ms_per_image": round(sum(times) / len(times), 2),
            "metadata": {k: v for k, v in info.items() if k != "labels"} | {"n_labels": len(info["labels"])},
        }
        for set_name, ids in set_ids.items():
            keep = set(ids)
            row[set_name] = {
                "standard_conf_0.001": evaluate(coco, ids, [d for d in low if d["image_id"] in keep]),
                "phone_conf_0.4": evaluate(coco, ids, [d for d in phone if d["image_id"] in keep]),
            }
        results.append(row)
        for set_name in set_ids:
            s, p = row[set_name]["standard_conf_0.001"], row[set_name]["phone_conf_0.4"]
            print(f'{name:30s} {set_name:9s} {row["size_mb"]:6.1f} MB {row["ms_per_image"]:6.2f} ms  '
                  f'mAP50 {s["map50"]:.3f} mAP50-95 {s["map50_95"]:.3f} | @0.4: mAP50 {p["map50"]:.3f} '
                  f'mAP50-95 {p["map50_95"]:.3f} P {p["precision"]:.3f} R {p["recall"]:.3f}', flush=True)

    eligible = [r for r in results if r["model"].startswith("yolo11")
                and r["ms_per_image"] <= MAX_MS and r["size_mb"] <= MAX_MB]
    winner = max(eligible, key=lambda r: r["holdout"]["standard_conf_0.001"]["map50_95"]) if eligible else None
    with_objects = {name: sum(1 for i in ids if coco.getAnnIds(imgIds=i, iscrowd=False))
                    for name, ids in set_ids.items()}
    report = {
        "setup": {
            "image_sets": {
                "holdout": f"{len(set_ids['holdout'])} COCO val2017 images in darknet's 5k hold-out list: "
                           f"unseen by YOLOv3 and YOLO11 ({with_objects['holdout']} have objects). Headline.",
                "random500": f"{N_IMAGES} random COCO val2017 images (seed {SEED}), "
                             f"{len(set(set_ids['random500']) & set(set_ids['holdout']))} of them in the hold-out; "
                             f"the rest were YOLOv3 training images ({with_objects['random500']} have objects)",
            },
            "yolov3_training_overlap": "darknet trainvalno5k = COCO 2014 train+val minus 5k.part; "
                                       "4357 of the 5000 val2017 images are in it",
            "holdout_list_source": HOLDOUT_URL,
            "preprocessing": "stretched to the model input (Vision .scaleFill)",
            "iou_threshold": IOU, "phone_confidence": PHONE_CONF, "standard_confidence": LOW_CONF,
            "compute_units": "ALL (Neural Engine allowed)", "metric": "pycocotools COCOeval bbox",
            "precision_recall": "COCOeval matching at IoU 0.5, crowd regions ignored, at confidence 0.4",
            "timing": f"mean MLModel.predict ms per image at confidence 0.4 over {len(images)} images "
                      "(after 10 warm-up), this Mac",
            "selection": f"best holdout mAP@0.5:0.95 (conf 0.001) among YOLO11 with <= {MAX_MS} ms "
                         f"and <= {MAX_MB} MB",
            "darknet_to_coco": DARKNET_TO_COCO,
        },
        "results": results,
        "chosen": winner["model"] if winner else None,
    }
    OUT.write_text(json.dumps(report, indent=2) + "\n")
    print("chosen:", report["chosen"], "->", OUT)
    if pick and winner:
        if CHOSEN.exists():
            shutil.rmtree(CHOSEN)
        shutil.copytree(HERE / winner["file"], CHOSEN)
        print("copied to", CHOSEN, f"{size_mb(CHOSEN):.1f} MB")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("step", choices=["export", "fetch", "bench"])
    ap.add_argument("--pick", action="store_true", help="bench: copy the chosen model to export/YOLO11.mlpackage")
    args = ap.parse_args()
    {"export": export, "fetch": fetch, "bench": lambda: bench(args.pick)}[args.step]()


if __name__ == "__main__":
    main()
