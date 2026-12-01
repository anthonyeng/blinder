"""Export the Everyday detector to Core ML for Vision, like YOLO11.mlpackage and YOLOE-Blinder.mlpackage.

format coreml, nms=True (pipeline ending in Apple's NonMaximumSuppression with iouThreshold and
confidenceThreshold inputs, so VNCoreMLRequest returns VNRecognizedObjectObservation with our 80 labels),
imgsz 640. Both int8 (8-bit palettized weights) and fp16 are exported; int8 ships if it keeps the held-out
accuracy (mAP@0.5 within 0.01 of fp16 on the test split), else fp16.

Writes:
    ../apple-detection/export/Everyday.mlpackage
    ../apple-detection/export/everyday_labels.json   labels in model order + shared/vocabulary.json ids
    results/coreml.json                              int8 vs fp16 accuracy, size, Mac latency

    uv run --project ../door-yolo python export_coreml.py --weights runs/everyday/weights/best.pt
    uv run --project ../door-yolo python export_coreml.py --weights weights/yolov8m-oiv7-everyday-init.pt --quick

Everything runs on the CPU (the GPU may be training). --quick exports fp16 only and skips the int8 vs fp16
accuracy check and the latency runs (results/coreml.json is left as it was).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import time
from pathlib import Path

import coremltools as ct
import numpy as np
from PIL import Image
from ultralytics import YOLO

import evaluate
from classes import NAMES

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
EXPORT = HERE.parent / "apple-detection" / "export"
PACKAGE = EXPORT / "Everyday.mlpackage"
LABELS = EXPORT / "everyday_labels.json"
CAND = HERE / "weights" / "coreml"

# our label -> shared/vocabulary.json id, where it is the same thing but named differently
SAME_AS = {"table": "dining_table", "television": "tv", "computer keyboard": "keyboard", "computer mouse": "mouse",
           "mobile phone": "cell_phone", "remote control": "remote", "houseplant": "potted_plant", "key": "keys",
           "cart": "shopping_cart", "traffic sign": "street_sign", "street light": "streetlight", "tap": "faucet"}


def size_mb(p: Path) -> float:
    return round(sum(f.stat().st_size for f in p.rglob("*") if f.is_file()) / 1e6, 1)


def describe(path: Path) -> dict:
    spec = ct.models.MLModel(str(path), skip_model_load=True).get_spec()
    nms = next(m.nonMaximumSuppression for m in spec.pipeline.models if m.WhichOneof("Type") == "nonMaximumSuppression")
    return {"inputs": [i.name for i in spec.description.input], "outputs": [o.name for o in spec.description.output],
            "iou_threshold_input": nms.iouThresholdInputFeatureName,
            "confidence_threshold_input": nms.confidenceThresholdInputFeatureName,
            "labels": list(nms.stringClassLabels.vector)}


def latency_ms(path: Path, n: int = 30) -> dict:
    out = {}
    img = Image.open(next((HERE / "data" / "images" / "test").glob("*.jpg"))).convert("RGB").resize((640, 640))
    for unit in ("ALL", "CPU_AND_NE", "CPU_AND_GPU"):
        m = ct.models.MLModel(str(path), compute_units=getattr(ct.ComputeUnit, unit))
        feed = {"image": img, "iouThreshold": 0.45, "confidenceThreshold": 0.4}
        for _ in range(3):
            m.predict(feed)
        t = time.perf_counter()
        for _ in range(n):
            m.predict(feed)
        out[unit] = round((time.perf_counter() - t) / n * 1000, 1)
    return out


def vocab_ids() -> dict[str, str | None]:
    v = json.loads((ROOT / "shared" / "vocabulary.json").read_text())["items"]
    ids = {i["id"] for i in v}
    by_en = {i["en"].lower(): i["id"] for i in v}
    by_coco = {i["coco"].lower(): i["id"] for i in v if i.get("coco")}
    out = {}
    for n in NAMES:
        cand = SAME_AS.get(n)
        out[n] = (cand if cand in ids else None) or by_en.get(n) or by_coco.get(n) or (n.replace(" ", "_") if n.replace(" ", "_") in ids else None)
    return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--weights", default=str(HERE / "runs" / "everyday" / "weights" / "best.pt"))
    ap.add_argument("--quick", action="store_true", help="fp16 only, no accuracy check or latency runs")
    a = ap.parse_args()
    CAND.mkdir(parents=True, exist_ok=True)
    # candidates are cached per weights file (path, size, mtime), so a new best.pt is always re-exported
    st = Path(a.weights).resolve().stat()
    tag = hashlib.sha1(f"{Path(a.weights).resolve()}:{st.st_size}:{st.st_mtime_ns}".encode()).hexdigest()[:8]
    made = {}
    for precision, flags in (("fp16", {"half": True}), ("int8", {"int8": True}))[: 1 if a.quick else 2]:
        dest = CAND / f"Everyday-{Path(a.weights).stem}-{tag}-{precision}.mlpackage"
        if not dest.exists():
            p = Path(YOLO(a.weights).export(format="coreml", nms=True, imgsz=640, device="cpu", **flags))
            shutil.move(str(p), dest)
        made[precision] = dest
    report = {}
    items = [] if a.quick else evaluate.load_split("test")
    for precision, path in ({} if a.quick else made).items():
        model = YOLO(str(path), task="detect")
        preds = evaluate.predict(model, "ours", items)
        r = evaluate.score(items, preds, None, None)
        report[precision] = {"mAP50": r["mAP50"], "mAP50_95": r["mAP50_95"], "phone": r["phone"],
                             "size_mb": size_mb(path), "mac_latency_ms": latency_ms(path)}
        print(precision, report[precision], flush=True)
    pick = "fp16" if a.quick else "int8" if report["int8"]["mAP50"] >= report["fp16"]["mAP50"] - 0.01 else "fp16"
    if PACKAGE.exists():
        shutil.rmtree(PACKAGE)
    model = ct.models.MLModel(str(made[pick]), skip_model_load=True)
    model.short_description = ("Blinder Everyday detector: YOLOv8m (Open Images V7 pretrained) fine-tuned on 80 everyday "
                               "classes from Open Images V7 + LVIS v1, incl. wallet, key, headphones, sculpture.")
    model.author = "Blinder team"
    model.license = ("Model: AGPL-3.0 (Ultralytics). Data: Open Images annotations CC BY 4.0, images CC BY 2.0; "
                     "LVIS annotations CC BY 4.0, COCO images Flickr terms.")
    model.user_defined_metadata["blinder.precision"] = pick
    model.user_defined_metadata["blinder.imgsz"] = "640"
    model.user_defined_metadata["blinder.weights"] = Path(a.weights).name
    model.save(str(PACKAGE))
    info = describe(PACKAGE)
    assert info["labels"] == NAMES, info["labels"][:5]
    vid = vocab_ids()
    LABELS.write_text(json.dumps({
        "about": "Class labels of export/Everyday.mlpackage in model order (Vision's "
                 "VNRecognizedObjectObservation.labels[0].identifier is the label). vocab_id = the "
                 "shared/vocabulary.json id when the label is the same thing, else null. Details: models/everyday/README.md.",
        "count": len(NAMES), "labels": NAMES, "vocab_id": vid}, indent=1, ensure_ascii=False))
    report["shipped"] = {"precision": pick, "path": str(PACKAGE.relative_to(ROOT)), "size_mb": size_mb(PACKAGE),
                         **{k: v for k, v in info.items() if k != "labels"}}
    if not a.quick:
        (HERE / "results" / "coreml.json").write_text(json.dumps(report, indent=1))
    print(json.dumps(report["shipped"], indent=1))
    print("vocab matches:", sum(v is not None for v in vid.values()), "of", len(vid))


if __name__ == "__main__":
    main()
