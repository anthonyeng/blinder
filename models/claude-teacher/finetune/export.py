"""Round 1, step 5: fuse the full 1,360-name vocabulary back into the fine-tuned YOLOE and export it to Core ML
exactly like export/YOLOE-Blinder.mlpackage (detection only, Apple NMS pipeline, int8, iouThreshold /
confidenceThreshold inputs, the same labels in the same order).

    models/claude-teacher/finetune/py.sh export.py export  --run neck   # -> apple-detection/weights/yoloe/ft1-neck.mlpackage
    models/claude-teacher/finetune/py.sh export.py verify  --model <mlpackage>
    models/claude-teacher/finetune/py.sh export.py forget  --model <mlpackage>   # COCO + LVIS, did it forget?
    models/claude-teacher/finetune/py.sh export.py publish --run neck   # -> export/YOLOE-Blinder-ft1.mlpackage + labels

`forget` reruns yoloe_blinder.py's benchmark harness (643 COCO val2017 holdout photos, LVIS v1 federated AP on
612 of them; Core ML, stretched to 640, IoU 0.45) on the fine-tuned model, to compare with the shipped model's
numbers in export/yoloe_results.json: the 63 trained names must not have cost the other 1,297.
"""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import os
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import train  # noqa: E402

APPLE = HERE.parent.parent / "apple-detection"
sys.path.insert(0, str(APPLE))
import yoloe_blinder as yb  # noqa: E402

CANDIDATES = APPLE / "weights" / "yoloe"
PUBLISHED = APPLE / "export" / "YOLOE-Blinder-ft1.mlpackage"
PUBLISHED_LABELS = APPLE / "export" / "yoloe_ft1_labels.json"
FORGET_OUT = train.FT1 / "eval"


def export(run: str) -> Path:
    import torch
    from ultralytics import YOLOE

    train.patch_text_encoder()
    names = [e["name"] for e in yb.load_vocab()]
    best = train.RUNS / run / "weights" / "best.pt"
    os.chdir(train.CLIP_DIR)
    model = YOLOE(str(best)).to("cpu")
    assert model.task == "detect", model.task
    tpe = model.model.get_text_pe(names)
    cached = train.CLIP_DIR / f"text_pe_yoloe-11m_{len(names)}.pt"
    if cached.exists():  # reprta was frozen: the shipped model's embeddings must come out the same
        ref = torch.load(cached).to(tpe.dtype)
        diff = (tpe - ref).abs().max().item()
        print(f"text embeddings vs shipped model: max |diff| {diff:.2e}")
        assert diff < 1e-3, diff
    model.set_classes(names, tpe)
    made = Path(model.export(format="coreml", nms=True, imgsz=640, int8=True))
    CANDIDATES.mkdir(parents=True, exist_ok=True)
    target = CANDIDATES / f"ft1-{run}.mlpackage"
    if target.exists():
        shutil.rmtree(target)
    shutil.move(str(made), target)
    print("exported", target, f"{yb.c11.size_mb(target):.1f} MB")
    return target


def verify(path: Path) -> dict:
    import coremltools as ct
    import numpy as np
    from PIL import Image

    m = ct.models.MLModel(str(path), compute_units=ct.ComputeUnit.ALL)
    spec = m.get_spec()
    shipped = ct.models.MLModel(str(yb.CHOSEN)).get_spec()
    labels = list(spec.pipeline.models[-1].nonMaximumSuppression.stringClassLabels.vector)
    ref_labels = json.loads(yb.LABELS_OUT.read_text())["labels"]
    ins = {i.name: i.type.WhichOneof("Type") for i in spec.description.input}
    outs = [o.name for o in spec.description.output]
    ok = {
        "labels_identical_to_shipped": labels == ref_labels,
        "n_labels": len(labels),
        "inputs": ins,
        "inputs_identical_to_shipped": ins == {i.name: i.type.WhichOneof("Type") for i in shipped.description.input},
        "outputs": outs,
        "outputs_identical_to_shipped": outs == [o.name for o in shipped.description.output],
        "spec_version": spec.specificationVersion,
        "pipeline": [x.WhichOneof("Type") for x in spec.pipeline.models],
        "size_mb": round(yb.c11.size_mb(path), 1),
    }
    img = sorted((train.FT1 / "images" / "test").iterdir())[0]
    inp = spec.description.input[0]
    photo = Image.open(img).convert("RGB").resize((inp.type.imageType.width, inp.type.imageType.height))
    out = m.predict({inp.name: photo, "iouThreshold": 0.45, "confidenceThreshold": 0.4})
    conf = np.asarray(out["confidence"])
    ok["sample"] = {"photo": img.name, "confidence_shape": list(conf.shape),
                    "coordinates_shape": list(np.asarray(out["coordinates"]).shape),
                    "top": sorted([(labels[int(r.argmax())], round(float(r.max()), 2)) for r in conf],
                                  key=lambda x: -x[1])[:8]}
    print(json.dumps(ok, indent=1))
    assert ok["labels_identical_to_shipped"] and ok["inputs_identical_to_shipped"] and ok["outputs_identical_to_shipped"]
    return ok


def forget(path: Path, tag: str) -> dict:
    import coremltools as ct
    from pycocotools.coco import COCO

    entries = yb.load_vocab()
    with contextlib.redirect_stdout(io.StringIO()):
        coco = COCO(str(yb.c11.ANNOTATIONS))
    holdout = yb.c11.image_sets(coco.dataset)["holdout"]
    ids = [i["id"] for i in holdout]
    images = [(i["id"], yb.c11.IMAGES / i["file_name"]) for i in holdout]
    coco_id = {c["name"]: c["id"] for c in coco.dataset["categories"]}
    strict, _ = yb.coco_maps(entries, coco_id)
    lvis_sub = yb.DATA / "lvis_v1_val_holdout.json"
    lvis = json.loads(yb.LVIS_JSON.read_text())
    to_lvis = yb.lvis_map(entries, lvis["categories"])
    lvis_ids = sorted({i["id"] for i in json.loads(lvis_sub.read_text())["images"]} & set(ids))
    del lvis
    model = ct.models.MLModel(str(path), compute_units=ct.ComputeUnit.ALL)
    info = yb.c11.describe(model)
    low, _ = yb.predict_all(model, info, images, yb.LOW_CONF, timed=False)
    to_coco = lambda conf: [{"image_id": i, "category_id": strict[j], "bbox": b, "score": s}  # noqa: E731
                            for i, j, b, s in low if j in strict and s >= conf]
    keep = set(lvis_ids)
    lv = [{"image_id": i, "category_id": to_lvis[j], "bbox": b, "score": s}
          for i, j, b, s in low if j in to_lvis and i in keep]
    row = {"model": str(path), "images": len(ids), "lvis_images": len(lvis_ids),
           "coco80_strict": {"standard_conf_0.001": yb.c11.evaluate(coco, ids, to_coco(yb.LOW_CONF)),
                             "phone_conf_0.4": yb.c11.evaluate(coco, ids, to_coco(yb.PHONE_CONF))},
           "lvis": {"standard_conf_0.001": yb.lvis_eval(lvis_sub, lvis_ids, lv),
                    "phone_conf_0.4": yb.lvis_eval(lvis_sub, lvis_ids, [d for d in lv if d["score"] >= yb.PHONE_CONF])}}
    shipped = next(r for r in json.loads(yb.RESULTS_OUT.read_text())["results"] if r["model"] == "yoloe-11m-int8")
    row["shipped_yoloe_11m_int8"] = {"coco80_strict": shipped["coco80_strict"], "lvis": shipped["lvis"]}
    FORGET_OUT.mkdir(parents=True, exist_ok=True)
    (FORGET_OUT / f"forget_{tag}.json").write_text(json.dumps(row, indent=1) + "\n")
    for name, r in (("fine-tuned", row), ("shipped", row["shipped_yoloe_11m_int8"])):
        c, p, lvs = r["coco80_strict"]["standard_conf_0.001"], r["coco80_strict"]["phone_conf_0.4"], r["lvis"]["standard_conf_0.001"]
        print(f"{name:10s} COCO mAP50 {c['map50']:.3f} mAP50-95 {c['map50_95']:.3f} | @0.4 P {p['precision']:.3f} "
              f"R {p['recall']:.3f} | LVIS AP {lvs['AP']:.3f} AP50 {lvs['AP50']:.3f} APr {lvs['APr']:.3f} "
              f"APc {lvs['APc']:.3f} APf {lvs['APf']:.3f}")
    return row


def publish(run: str) -> None:
    src = CANDIDATES / f"ft1-{run}.mlpackage"
    if PUBLISHED.exists():
        shutil.rmtree(PUBLISHED)
    shutil.copytree(src, PUBLISHED)
    labels = json.loads(yb.LABELS_OUT.read_text())
    labels["about"] = ("Class labels of export/YOLOE-Blinder-ft1.mlpackage (round-1 fine-tune on Claude-labelled "
                       "photos, models/claude-teacher/FINETUNE.md) in model order: identical to yoloe_labels.json, "
                       "the vocabulary was fused back after fine-tuning. vocab_id = the shared/vocabulary.json id.")
    labels["fine_tuned_classes"] = json.loads((train.FT1 / "classes_ft1.json").read_text())["classes"]
    labels["fine_tuned_classes"] = [c["name"] for c in labels["fine_tuned_classes"]]
    PUBLISHED_LABELS.write_text(json.dumps(labels, indent=1, ensure_ascii=False) + "\n")
    print("published", PUBLISHED, f"{yb.c11.size_mb(PUBLISHED):.1f} MB", "+", PUBLISHED_LABELS)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["export", "verify", "forget", "publish"])
    ap.add_argument("--run")
    ap.add_argument("--model")
    ap.add_argument("--tag", default="ft1")
    a = ap.parse_args()
    if a.cmd == "export":
        verify(export(a.run))
    elif a.cmd == "verify":
        verify(Path(a.model))
    elif a.cmd == "forget":
        forget(Path(a.model), a.tag)
    else:
        publish(a.run)


if __name__ == "__main__":
    main()
