"""Export the door detector to Core ML for the iPhone (Neural Engine) and smoke-test it.

    uv run python export_coreml.py              # 640 x 640 input
    uv run python export_coreml.py --imgsz 416  # smaller, faster, less accurate on far doors

The package includes non-maximum suppression, so Vision's VNCoreMLRequest returns
VNRecognizedObjectObservation objects labelled "door" directly. Weights are stored as FP16.
Output: export/DoorYOLO.mlpackage, plus export/coreml_smoke_test.json with the boxes found on a
held-out validation image that contains a door.
"""

from __future__ import annotations

import argparse
import json
import shutil
from pathlib import Path

import coremltools as ct
from PIL import Image
from ultralytics import YOLO

HERE = Path(__file__).resolve().parent
DATA = HERE / "data"
EXPORT = HERE / "export"
PACKAGE = EXPORT / "DoorYOLO.mlpackage"


def iou_xywh(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    """IoU of two normalized center-x, center-y, width, height boxes."""
    ax1, ay1, ax2, ay2 = a[0] - a[2] / 2, a[1] - a[3] / 2, a[0] + a[2] / 2, a[1] + a[3] / 2
    bx1, by1, bx2, by2 = b[0] - b[2] / 2, b[1] - b[3] / 2, b[0] + b[2] / 2, b[1] + b[3] / 2
    iw, ih = max(0.0, min(ax2, bx2) - max(ax1, bx1)), max(0.0, min(ay2, by2) - max(ay1, by1))
    inter = iw * ih
    union = a[2] * a[3] + b[2] * b[3] - inter
    return inter / union if union > 0 else 0.0


def pick_smoke_image() -> tuple[Path, list[tuple[float, float, float, float]]]:
    """A val image whose largest door covers a good part of the frame (a 'door ahead' case)."""
    best: tuple[float, Path, list[tuple[float, float, float, float]]] | None = None
    for label in sorted((DATA / "labels" / "val").glob("*.txt")):
        boxes = [tuple(map(float, line.split()[1:])) for line in label.read_text().splitlines() if line.strip()]
        if not boxes:
            continue
        area = max(w * h for _, _, w, h in boxes)
        if 0.15 < area < 0.6 and (best is None or area > best[0]):
            best = (area, DATA / "images" / "val" / f"{label.stem}.jpg", boxes)  # type: ignore[arg-type]
    if best is None:
        raise SystemExit("no suitable validation image found")
    return best[1], best[2]


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--imgsz", type=int, default=640)
    args = ap.parse_args()

    weights = EXPORT / "door-yolo.pt"
    if not weights.exists():
        raise SystemExit("export/door-yolo.pt is missing: run train.py first")

    exported = Path(YOLO(str(weights)).export(format="coreml", nms=True, half=True, imgsz=args.imgsz))
    if PACKAGE.exists():
        shutil.rmtree(PACKAGE)
    shutil.move(str(exported), PACKAGE)

    model = ct.models.MLModel(str(PACKAGE))
    model.short_description = (
        "Blinder door detector: Ultralytics YOLO nano fine-tuned on the Open Images 'Door' class. "
        "A proactive hint only; it never says that a way is clear."
    )
    model.author = "Blinder team (Images + Database area)"
    model.license = "Model: AGPL-3.0 (Ultralytics). Data: Open Images annotations CC BY 4.0, images CC BY 2.0."
    model.user_defined_metadata["blinder.class"] = "door"
    model.user_defined_metadata["blinder.imgsz"] = str(args.imgsz)
    # Save next to it, then swap: MLModel.save() deletes the destination first, which here
    # would also be the package the model was loaded from.
    staged = PACKAGE.with_name(PACKAGE.stem + ".staged.mlpackage")
    if staged.exists():
        shutil.rmtree(staged)
    model.save(str(staged))
    shutil.rmtree(PACKAGE)
    staged.rename(PACKAGE)

    # ---- smoke test: load the saved package and run it on a held-out image
    model = ct.models.MLModel(str(PACKAGE), compute_units=ct.ComputeUnit.ALL)
    spec = model.get_spec()
    inputs = {i.name: i.type.WhichOneof("Type") for i in spec.description.input}
    outputs = {o.name: o.type.WhichOneof("Type") for o in spec.description.output}
    labels: list[str] = []
    if spec.WhichOneof("Type") == "pipeline":
        nms = spec.pipeline.models[-1]
        if nms.WhichOneof("Type") == "nonMaximumSuppression":
            labels = list(nms.nonMaximumSuppression.stringClassLabels.vector)

    image_path, truth = pick_smoke_image()
    size = spec.description.input[0].type.imageType
    # Vision scales the camera frame to the model input (imageCropAndScaleOption = .scaleFill);
    # a plain resize does the same thing here.
    img = Image.open(image_path).convert("RGB").resize((size.width, size.height))
    out = model.predict({"image": img, "iouThreshold": 0.45, "confidenceThreshold": 0.25})
    detections = [
        {"confidence": round(float(c[0]), 3), "box_xywh": [round(float(v), 3) for v in xywh]}
        for c, xywh in zip(out["confidence"], out["coordinates"], strict=True)
    ]
    for d in detections:
        d["best_iou_with_truth"] = round(max(iou_xywh(tuple(d["box_xywh"]), t) for t in truth), 3)

    report = {
        "package": "export/DoorYOLO.mlpackage",
        "model_type": spec.WhichOneof("Type"),
        "inputs": inputs,
        "outputs": outputs,
        "input_size": [size.width, size.height],
        "class_labels": labels,
        "image": f"val/{image_path.name}",
        "ground_truth_xywh": [[round(v, 3) for v in t] for t in truth],
        "detections": detections,
    }
    (EXPORT / "coreml_smoke_test.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))
    size_mb = sum(p.stat().st_size for p in PACKAGE.rglob("*") if p.is_file()) / 1e6
    print(f"Saved {PACKAGE} ({size_mb:.1f} MB)")


if __name__ == "__main__":
    main()
