"""Held-out evaluation of YOLO11m (COCO, the phone's model), YOLOv8m-oiv7 as-is, and the Everyday model.

Two held-out sets, never trained on:
    test        Open Images V7 test/validation images (15 % hash split); all 80 classes, mAP like COCO.
    test_lvis   LVIS v1 validation images picked for wallet, key, earbuds, statues, phones, benches, ...
                LVIS labels are federated (not exhaustive), so per image only the classes LVIS verified
                (a box, or listed in neg_category_ids) are scored, as in the official LVIS evaluation.

For every model: mAP@0.5, mAP@0.5:0.95 and per-class AP (predictions at conf 0.001), plus precision and
recall at the phone's confidence 0.4 (IoU 0.5). Predictions of other models are mapped to our classes by
name (classes.py); several source classes mapped to one of ours are merged by per-class NMS.

Then the confusion check: for every wallet / headphones / sculpture / mobile phone box in both sets, what
does each model say there at conf 0.4 (the most confident box with IoU >= 0.5, in the model's own words)?

    uv run --project ../door-yolo python evaluate.py --everyday runs/everyday/weights/best.pt

Core ML (--coreml NAME=path.mlpackage[:labels.json], repeatable): the exported phone models, run the way the
phone runs them: coremltools on the CPU + Neural Engine (never the GPU), the photo stretched to 640x640
(Vision's .scaleFill, no letterbox), Apple's NMS with the phone's iouThreshold 0.45 and confidenceThreshold
0.001 for mAP, one label per box (the arg-max = Vision's labels[0]), at most 300 boxes. Labels come from the
model's NMS layer (or labels.json) and map to our classes by name or app vocabulary id (coreml_mapping).
--phone-report then writes results/phone_comparison.md (today's YOLO11 + YOLOE vs Everyday, per class):

    X=../apple-detection/export
    uv run --project ../door-yolo python evaluate.py --skip-baselines --tag=-coreml \
        --coreml "YOLO11 (Core ML)=$X/YOLO11.mlpackage" \
        --coreml "YOLOE-Blinder (Core ML)=$X/YOLOE-Blinder.mlpackage:$X/yoloe_labels.json" \
        --coreml "Everyday (Core ML)=$X/Everyday.mlpackage:$X/everyday_labels.json" --phone-report
"""

from __future__ import annotations

import argparse
import json
import re
import time
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np
import torch
from torchvision.ops import batched_nms, box_iou
from ultralytics import YOLO
from ultralytics.models.yolo.detect.val import DetectionValidator
from ultralytics.utils.metrics import ap_per_class

from classes import CLASSES, NAMES

HERE = Path(__file__).resolve().parent
DATA = HERE / "data"
W = HERE.parent / "weights" / "yolo"
LVIS_VAL = HERE.parent / "apple-detection" / "data" / "lvis_v1_val.json"
EVERYDAY_LABELS = HERE.parent / "apple-detection" / "export" / "everyday_labels.json"  # our label -> app vocab id
RESULTS = HERE / "results"
PHONE_CONF = 0.4
PHONE_IOU = 0.45  # the iouThreshold the app feeds Apple's NMS
CONFUSION = ["wallet", "headphones", "sculpture", "mobile phone", "key"]
CID = {n: i for i, n in enumerate(NAMES)}
LVIS_ONLY = ["wallet", "key", "headphones", "sculpture", "mobile phone", "bench", "scissors", "remote control",
             "towel", "toilet paper", "stop sign"]  # the classes test_lvis scores


# Objects365 (D-FINE obj365 checkpoints on Hugging Face) -> our classes. No O365 class for: stairs, door,
# door handle, window, shelf, bookcase, light switch, sculpture, sunglasses, coin.
O365 = {
    "person": ["Person"], "car": ["Car", "SUV", "Van", "Sports Car"], "bus": ["Bus"],
    "truck": ["Truck", "Pickup Truck", "Heavy Truck"], "bicycle": ["Bicycle"], "motorcycle": ["Motorcycle"],
    "traffic light": ["Traffic Light"], "traffic sign": ["Traffic Sign", "Speed Limit Sign", "Crosswalk Sign"],
    "stop sign": ["Stop Sign"], "street light": ["Street Lights"], "bench": ["Bench"], "trash can": ["Trash bin Can"],
    "fire hydrant": ["Fire Hydrant"], "wheelchair": ["Wheelchair"], "cart": ["Trolley"], "chair": ["Chair"],
    "couch": ["Couch"], "bed": ["Bed"], "table": ["Desk", "Dinning Table", "Coffee Table", "Side Table"],
    "cabinet": ["Cabinet/shelf", "Nightstand"], "lamp": ["Lamp"], "mirror": ["Mirror"], "clock": ["Clock"],
    "vase": ["Vase"], "houseplant": ["Potted Plant"], "sink": ["Sink"], "toilet": ["Toilet"], "bathtub": ["Bathtub"],
    "tap": ["Faucet"], "towel": ["Towel"], "toilet paper": ["Toilet Paper"], "refrigerator": ["Refrigerator"],
    "microwave": ["Microwave"], "oven": ["Oven"], "stove": ["Gas stove"], "kettle": ["Kettle"],
    "washing machine": ["Washing Machine/Drying Machine"], "fan": ["Fan"], "bottle": ["Bottle"], "cup": ["Cup"],
    "wine glass": ["Wine Glass"], "bowl": ["Bowl/Basin"], "plate": ["Plate"], "knife": ["Knife"], "fork": ["Fork"],
    "spoon": ["Spoon"], "television": ["Monitor/TV"], "laptop": ["Laptop"], "computer keyboard": ["Keyboard"],
    "computer mouse": ["Mouse"], "mobile phone": ["Cell Phone"], "tablet": ["Tablet"], "remote control": ["Remote"],
    "headphones": ["Head Phone", "earphone"], "glasses": ["Glasses"], "watch": ["Watch"],
    "handbag": ["Handbag/Satchel"], "backpack": ["Backpack"], "suitcase": ["Luggage", "Briefcase"],
    "umbrella": ["Umbrella"], "wallet": ["Wallet/Purse"], "key": ["Key"], "pen": ["Pen/Pencil", "Marker"],
    "book": ["Book"], "scissors": ["Scissors"], "box": ["Storage box"], "dog": ["Dog"], "cat": ["Cat"],
    "bird": ["Wild Bird", "Pigeon", "Duck", "Chicken", "Goose", "Swan", "Parrot", "Penguin"],
}


class HFDetector:
    """A Hugging Face transformers detector (e.g. D-FINE trained on Objects365) behind YOLO's predict()."""

    def __init__(self, repo: str) -> None:
        from transformers import AutoImageProcessor, AutoModelForObjectDetection

        self.proc = AutoImageProcessor.from_pretrained(repo)
        self.model = AutoModelForObjectDetection.from_pretrained(repo).to("mps").eval()
        self.names = {int(k): v for k, v in self.model.config.id2label.items()}

    def predict(self, paths, conf=0.001, **_):
        from PIL import Image

        ims = [Image.open(p).convert("RGB") for p in paths]
        with torch.no_grad():
            inputs = self.proc(images=ims, return_tensors="pt").to("mps")
            outs = self.model(**inputs)
        res = self.proc.post_process_object_detection(outs, threshold=conf, target_sizes=[(i.height, i.width) for i in ims])
        out = []
        for im, r in zip(ims, res):
            out.append(_Boxes(r["boxes"].cpu() / torch.tensor([im.width, im.height, im.width, im.height]),
                              r["scores"].cpu(), r["labels"].cpu()))
        return out


class _Boxes:
    def __init__(self, xyxyn, conf, cls) -> None:
        self.boxes = self
        self.xyxyn, self.conf, self.cls = xyxyn, conf, cls


class CoreMLDetector:
    """A Vision detector (.mlpackage ending in Apple's NMS) behind YOLO's predict(), run as on the phone.

    CPU + Neural Engine only (the GPU is left to training). Image by image: the photo is stretched to the
    model's input size (.scaleFill), NMS gets iouThreshold 0.45 and the requested confidenceThreshold. Each box
    keeps its arg-max label, as Vision reports it (labels[0]); the 300 most confident boxes are kept."""

    def __init__(self, path: Path, labels_json: Path | None = None) -> None:
        import coremltools as ct

        self.model = ct.models.MLModel(str(path), compute_units=ct.ComputeUnit.CPU_AND_NE)
        spec = self.model.get_spec()
        nms = next(m.nonMaximumSuppression for m in spec.pipeline.models
                   if m.WhichOneof("Type") == "nonMaximumSuppression")
        image = next(i for i in spec.description.input if i.type.WhichOneof("Type") == "imageType")
        self.input = image.name
        self.size = (image.type.imageType.width, image.type.imageType.height)
        labels, vocab_ids = list(nms.stringClassLabels.vector), {}
        if labels_json is not None:
            d = json.loads(labels_json.read_text())
            given = d["labels"] if isinstance(d, dict) else d
            assert len(given) == len(labels), (labels_json, len(given), len(labels))
            labels, vocab_ids = given, (d.get("vocab_id") or {}) if isinstance(d, dict) else {}
        self.names = dict(enumerate(labels))
        self.mapping = coreml_mapping(self.names, vocab_ids)
        self.info = {"input": f"{self.input} {self.size[0]}x{self.size[1]}", "n_labels": len(labels),
                     "per_class_nms": nms.pickTop.perClass,
                     "exported": spec.description.metadata.userDefined.get("date"),
                     **_package_id(path)}
        self.seconds, self.images = 0.0, 0

    def predict(self, paths, conf=0.001, **_):  # Ultralytics' iou / imgsz / device / ... do not apply
        from PIL import Image

        out = []
        for p in paths:
            photo = Image.open(p).convert("RGB")
            feed = {self.input: photo.resize(self.size, Image.BILINEAR),  # stretched, like Vision .scaleFill
                    "iouThreshold": PHONE_IOU, "confidenceThreshold": conf}
            t0 = time.perf_counter()
            r = self.model.predict(feed)
            self.seconds += time.perf_counter() - t0
            self.images += 1
            scores = np.asarray(r["confidence"], dtype=np.float32).reshape(-1, len(self.names))
            cxcywh = np.asarray(r["coordinates"], dtype=np.float32).reshape(-1, 4)
            cls = scores.argmax(1)
            s = scores[np.arange(len(cls)), cls]
            keep = np.argsort(-s, kind="stable")[:300]
            keep = keep[s[keep] >= conf]
            cx, cy, w, h = cxcywh[keep].T
            xyxyn = np.clip(np.stack([cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2], 1), 0, 1).reshape(-1, 4)
            out.append(_Boxes(torch.from_numpy(xyxyn), torch.from_numpy(s[keep].copy()),
                              torch.from_numpy(cls[keep].astype(np.int64))))
        return out


def _package_id(path: Path) -> dict:
    """When the weights inside a .mlpackage were written, and a short hash of them (loading the package touches
    Manifest.json, so the package's own date says nothing)."""
    import hashlib

    files = sorted(f for f in (path / "Data").rglob("*") if f.is_file())
    h = hashlib.sha256()
    for f in files:
        with f.open("rb") as fh:
            while chunk := fh.read(1 << 20):
                h.update(chunk)
    newest = max(f.stat().st_mtime for f in files)
    return {"weights_written": time.strftime("%Y-%m-%d %H:%M", time.localtime(newest)), "sha256": h.hexdigest()[:12]}


def _norm(name: str) -> str:
    return re.sub(r"\s+", " ", name.strip().lower())


def coreml_names() -> dict[str, int]:
    """Lower-cased label -> our class, for Core ML models (YOLO11's COCO names, YOLOE's 1,360 names, ours):
    our label, its Open Images names, its LVIS names with `_` as spaces (also without the "(...)" qualifier,
    as YOLOE spells them: statue_(sculpture) -> "statue") and its COCO name (YOLOE also has COCO's names)."""
    out: dict[str, int] = {}
    for label, (oi, lv, coco) in CLASSES.items():
        names = {label, *oi, *([coco] if coco else [])}
        for n in lv:
            n = n.replace("_", " ")
            names |= {n, re.sub(r"\s*\([^)]*\)", "", n)}
        for n in map(_norm, names):
            assert out.get(n, CID[label]) == CID[label], f"{n!r} names two classes: {NAMES[out[n]]}, {label}"
            out[n] = CID[label]
    return out


def coreml_mapping(labels: dict[int, str], vocab_ids: dict[str, str | None]) -> dict[int, int]:
    """Model class index -> our class: by name (coreml_names), else by the app's vocabulary id when the labels
    file gives one (YOLOE "phone", "fridge", "plant", "eyeglasses", "keys" are the items the app announces for
    Everyday's mobile phone, refrigerator, houseplant, glasses, key; ids from everyday_labels.json)."""
    by_name = coreml_names()
    ours = json.loads(EVERYDAY_LABELS.read_text())["vocab_id"] if vocab_ids else {}
    by_vocab = {v: CID[label] for label, v in ours.items() if v}
    out = {}
    for i, n in labels.items():
        c = by_name.get(_norm(n), by_vocab.get(vocab_ids.get(n) or ""))
        if c is not None:
            out[i] = c
    return out


def mapping_for(model_names: dict[int, str], kind: str) -> dict[int, int]:
    out: dict[int, int] = {}
    if kind == "o365":
        rev = {n: CID[label] for label, ns in O365.items() for n in ns}
        return {i: rev[n] for i, n in model_names.items() if n in rev}
    for label, (oi, _, coco) in CLASSES.items():
        for i, n in model_names.items():
            if (kind == "oi" and n in oi) or (kind == "coco" and n == coco) or (kind == "ours" and n == label):
                out[i] = CID[label]
    return out


def load_split(split: str) -> list[tuple[Path, np.ndarray]]:
    out = []
    for img in sorted((DATA / "images" / split).glob("*.jpg")):
        lbl = DATA / "labels" / split / f"{img.stem}.txt"
        rows = [list(map(float, l.split())) for l in lbl.read_text().splitlines() if l.strip()] if lbl.exists() else []
        out.append((img, np.array(rows, dtype=np.float32).reshape(-1, 5)))
    return out


def lvis_scored_classes() -> dict[str, set[int]]:
    """test_lvis image stem -> our classes LVIS verified for that image (negatives from neg_category_ids)."""
    text = LVIS_VAL.read_text()  # decode only "categories" and "images": the 200 MB of polygons would take GBs
    dec = json.JSONDecoder()
    d = {k: dec.raw_decode(text, text.index(f'"{k}": [') + len(k) + 4)[0] for k in ("categories", "images")}
    del text
    by_name = {c["name"]: c["id"] for c in d["categories"]}
    cat_to_cls = {by_name[n]: CID[label] for label, (_, lv, _) in CLASSES.items() for n in lv if n in by_name}
    out = {}
    for im in d["images"]:
        stem = "lvisval_" + im["coco_url"].rsplit("/", 1)[-1][:-4]
        out[stem] = {cat_to_cls[c] for c in im.get("neg_category_ids", []) if c in cat_to_cls}
    return out


def predict(model: YOLO, kind: str, items, conf: float = 0.001):
    """-> list of (boxes xyxy normalized [N,4], conf [N], our cls [N], raw names list) per image."""
    mp = model.mapping if kind == "coreml" else mapping_for(model.names, kind)
    out = []
    for i in range(0, len(items), 16):
        batch = [str(p) for p, _ in items[i:i + 16]]
        if kind == "coreml":  # CPU + Neural Engine, the phone's own NMS settings
            res = model.predict(batch, conf=conf)
        else:
            res = model.predict(batch, conf=conf, iou=0.6, imgsz=640, max_det=300, verbose=False, device="mps",
                                half=False)
        for r in res:
            b = r.boxes
            xyxyn = b.xyxyn.cpu()
            c = b.conf.cpu()
            raw = b.cls.cpu().long()
            ours = torch.tensor([mp.get(int(k), -1) for k in raw], dtype=torch.long)
            names = [model.names[int(k)] for k in raw]
            keep = (ours >= 0).nonzero().flatten()
            xy, cc, oo = xyxyn[keep], c[keep], ours[keep]
            if len(keep):
                k2 = batched_nms(xy, cc, oo, 0.6)  # merge e.g. Open Images "Man" + "Person" boxes
                xy, cc, oo = xy[k2], cc[k2], oo[k2]
            out.append({"xy": xy, "conf": cc, "cls": oo, "all_xy": xyxyn, "all_conf": c, "all_names": names})
    return out


def to_xyxy(lbl: np.ndarray) -> torch.Tensor:
    t = torch.from_numpy(lbl[:, 1:5])
    return torch.stack([t[:, 0] - t[:, 2] / 2, t[:, 1] - t[:, 3] / 2, t[:, 0] + t[:, 2] / 2, t[:, 1] + t[:, 3] / 2], 1)


def score(items, preds, scored: dict[str, set[int]] | None, only: set[int] | None):
    v = DetectionValidator.__new__(DetectionValidator)
    v.iouv = torch.linspace(0.5, 0.95, 10)
    tps, confs, pcls, tcls = [], [], [], []
    for (img, lbl), p in zip(items, preds):
        gt_cls = torch.from_numpy(lbl[:, 0]).long()
        gt_xy = to_xyxy(lbl)
        pc, pconf, pxy = p["cls"], p["conf"], p["xy"]
        allowed = None
        if scored is not None:  # LVIS: only classes verified for this image
            allowed = set(gt_cls.tolist()) | scored.get(img.stem, set())
        if only is not None:
            allowed = (allowed if allowed is not None else set(range(len(NAMES)))) & only
        if allowed is not None:
            m = torch.tensor([int(c) in allowed for c in pc], dtype=torch.bool)
            pc, pconf, pxy = pc[m], pconf[m], pxy[m]
            g = torch.tensor([int(c) in allowed for c in gt_cls], dtype=torch.bool)
            gt_cls, gt_xy = gt_cls[g], gt_xy[g]
        tcls.append(gt_cls.numpy())
        if len(pc) == 0:
            continue
        if len(gt_cls):
            tp = v.match_predictions(pc, gt_cls, box_iou(gt_xy, pxy))
            tp = (tp.cpu().numpy() if isinstance(tp, torch.Tensor) else np.asarray(tp)).astype(bool)
        else:
            tp = np.zeros((len(pc), 10), dtype=bool)
        tps.append(tp)
        confs.append(pconf.numpy())
        pcls.append(pc.numpy())
    tcls_all = np.concatenate(tcls) if tcls else np.zeros(0)
    if not tps:
        return {"mAP50": 0.0, "mAP50_95": 0.0, "per_class": {}, "phone": {}}
    tp, conf, pc = np.concatenate(tps), np.concatenate(confs), np.concatenate(pcls)
    res = ap_per_class(tp, conf, pc, tcls_all, plot=False)
    ap, ucls = res[5], res[6]  # ap [nc, 10], unique classes
    present = np.unique(tcls_all).astype(int)
    per_class = {}
    for c in present:  # classes a model never predicts still count, with AP 0
        hit = np.where(ucls == c)[0]
        a = ap[hit[0]] if len(hit) else np.zeros(10)
        n_gt = int((tcls_all == c).sum())
        at = conf >= PHONE_CONF
        tp_c = int(tp[at & (pc == c), 0].sum())
        n_pred = int((at & (pc == c)).sum())
        per_class[NAMES[c]] = {"n_gt": n_gt, "AP50": round(float(a[0]), 4), "AP50_95": round(float(a.mean()), 4),
                               "P@0.4": round(tp_c / n_pred, 4) if n_pred else None, "R@0.4": round(tp_c / n_gt, 4)}
    at = conf >= PHONE_CONF
    phone = {"precision": round(float(tp[at, 0].sum() / max(1, at.sum())), 4),
             "recall": round(float(tp[at, 0].sum() / max(1, len(tcls_all))), 4)}
    return {"mAP50": round(float(np.mean([v["AP50"] for v in per_class.values()])), 4),
            "mAP50_95": round(float(np.mean([v["AP50_95"] for v in per_class.values()])), 4),
            "n_classes": len(per_class), "n_images": len(items), "per_class": per_class, "phone": phone}


def confusion(items, preds) -> dict[str, Counter]:
    out: dict[str, Counter] = defaultdict(Counter)
    for (img, lbl), p in zip(items, preds):
        if not len(lbl):
            continue
        gt_xy = to_xyxy(lbl)
        keep = p["all_conf"] >= PHONE_CONF
        pxy = p["all_xy"][keep]
        pconf = p["all_conf"][keep]
        pn = [n for n, k in zip(p["all_names"], keep.tolist()) if k]
        for j, c in enumerate(lbl[:, 0].astype(int)):
            name = NAMES[c]
            if name not in CONFUSION:
                continue
            if len(pxy) == 0:
                out[name]["(nothing)"] += 1
                continue
            ious = box_iou(gt_xy[j:j + 1], pxy)[0]
            cand = (ious >= 0.5).nonzero().flatten()
            if len(cand) == 0:
                out[name]["(nothing)"] += 1
                continue
            best = cand[pconf[cand].argmax()]
            out[name][pn[int(best)].lower()] += 1
    return out


PHONE_TODAY = ("YOLO11 (Core ML)", "YOLOE-Blinder (Core ML)")  # --phone-report: what the app runs today
CANDIDATE = "Everyday (Core ML)"


def coreml_arg(s: str) -> tuple[str, Path, Path | None]:
    """NAME=path.mlpackage[:labels.json] -> (NAME, model path, labels path or None)."""
    title, _, rest = s.partition("=")
    path, _, labels = rest.partition(".mlpackage:")
    path = path if path.endswith(".mlpackage") else path + ".mlpackage"
    if not title or not Path(path).exists():
        raise SystemExit(f"--coreml {s!r}: want NAME=path.mlpackage[:labels.json] with an existing model")
    return title, Path(path), Path(labels) if labels else None


def label_check(model: CoreMLDetector) -> dict:
    """Which of our 80 classes the model's labels reach (coreml_mapping), and with which of its labels."""
    mp = model.mapping
    hits: dict[str, list[str]] = {n: [] for n in NAMES}
    for i, c in mp.items():
        hits[NAMES[c]].append(model.names[i])
    return {"labels_mapped": len(mp), "classes_without_label": [n for n, v in hits.items() if not v],
            "labels_per_class": {n: v for n, v in hits.items() if v}}


def phone_report(results: dict, note: str = "") -> str:
    """results/phone_comparison.md: per class AP50 of today's two phone detectors, their per-class max, Everyday."""
    for t in (*PHONE_TODAY, CANDIDATE):
        if t not in results:
            raise SystemExit(f"--phone-report needs {t!r} in the results (run it with --coreml first)")
    y11, ye = PHONE_TODAY
    cand = results[CANDIDATE]
    lines = [
        "# Phone today vs Everyday, per class (Core ML, held-out photos)", "",
        "Written by `evaluate.py --phone-report` from `eval-coreml.json`."
        + (f" {note}" if note else ""), "",
        f"Everyday model scored: `{cand['weights']}`, weights written {cand.get('weights_written', '?')} "
        f"(sha256 {cand.get('sha256', '?')}).", "",
        "How: the three `.mlpackage` files in `models/apple-detection/export`, run with coremltools on the Mac's "
        "CPU + Neural Engine as the phone runs them: photo stretched to 640x640 (Vision `.scaleFill`), Apple NMS "
        "with iouThreshold 0.45 and confidenceThreshold 0.001, one label per box (the arg-max, Vision's "
        "`labels[0]`), at most 300 boxes. Labels map to our 80 classes by name (our label, its Open Images, LVIS "
        "and COCO names; `classes.py`), and YOLOE's also by the app's vocabulary id (its \"phone\", \"fridge\", "
        "\"plant\", \"eyeglasses\", \"keys\", \"keychain\" are announced as the same items). AP50 per class; "
        "mAP50 = mean over the classes with ground truth. A model with no label for a class scores 0 there (shown "
        "as `-`).", "",
        "- `test`: 1,238 Open Images photos, every class with boxes there.",
        "- `test_lvis`: 1,863 LVIS photos, 11 classes, federated (a class counts on a photo only if LVIS "
        "verified it there).", "",
        "**Phone today = per class, the better of YOLO11 and YOLOE. This is an upper bound on today's merged "
        "output**, not what the app scores: the app keeps YOLO11's boxes for the classes YOLO11 knows and uses "
        "YOLOE only for the rest (`ItemDetector.mergedOpen`), so it cannot pick the better model per class.", "",
        "## Overall", "",
        "| split | classes | YOLO11 | YOLOE | phone today (max) | Everyday | Everyday - phone today |",
        "|---|---:|---:|---:|---:|---:|---:|",
    ]
    tables, losses = [], []
    for split in ("test", "test_lvis"):
        pcs = {t: results[t][split]["per_class"] for t in (y11, ye, CANDIDATE)}
        miss = {t: set(results[t].get("label_check", {}).get("classes_without_label", [])) for t in pcs}
        rows = []
        for c, v in pcs[CANDIDATE].items():
            a, b, e = pcs[y11][c]["AP50"], pcs[ye][c]["AP50"], v["AP50"]
            rows.append((c, v["n_gt"], a, b, max(a, b), e))
        m = [float(np.mean([r[k] for r in rows])) for k in (2, 3, 4, 5)]
        lines.append(f"| {split} | {len(rows)} | {m[0]:.3f} | {m[1]:.3f} | {m[2]:.3f} | {m[3]:.3f} | "
                     f"{m[3] - m[2]:+.3f} |")

        def cell(t: str, c: str, ap: float) -> str:
            return "-" if c in miss[t] else f"{ap:.3f}"

        tables += [f"## Per class, {split}", "",
                   "| class | boxes | YOLO11 | YOLOE | phone today (max) | Everyday | Everyday - phone today |",
                   "|---|---:|---:|---:|---:|---:|---:|"]
        for c, n, a, b, mx, e in rows:
            tables.append(f"| {c} | {n} | {cell(y11, c, a)} | {cell(ye, c, b)} | {mx:.3f} | {e:.3f} | "
                          f"{e - mx:+.3f} |")
        tables.append("")
        lost = sorted((r for r in rows if round(r[5] - r[4], 3) < 0), key=lambda r: r[5] - r[4])
        losses += [f"### {split}: Everyday loses on {len(lost)} of {len(rows)} classes", ""]
        losses += [f"- {c} ({n} boxes): {e:.3f} vs {mx:.3f} ({e - mx:+.3f}; better today: "
                   f"{'YOLO11' if a >= b else 'YOLOE'})" for c, n, a, b, mx, e in lost] or ["- none"]
        losses.append("")
    lines += ["", "## Where Everyday loses to phone today (largest gap first; gaps under 0.0005 count as ties; "
              "a class with few boxes is a noisy AP)", "", *losses, *tables]
    no_label = {t: results[t].get("label_check", {}).get("classes_without_label") for t in (y11, ye, CANDIDATE)}
    lines += ["## Classes a model has no label for", ""]
    lines += [f"- {t}: {', '.join(v) if v else 'none'}" for t, v in no_label.items() if v is not None]
    return "\n".join(lines) + "\n"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--everyday", default=None, help="trained weights (.pt) to include")
    ap.add_argument("--skip-baselines", action="store_true")
    ap.add_argument("--tag", default="")
    ap.add_argument("--o365", default=None, help="HF repo of an Objects365 detector, e.g. ustc-community/dfine-medium-obj365")
    ap.add_argument("--coreml", action="append", default=[], metavar="NAME=path.mlpackage[:labels.json]",
                    help="a Core ML detector run as on the phone (CPU + Neural Engine); repeatable")
    ap.add_argument("--phone-report", action="store_true",
                    help=f"write results/phone_comparison.md from {PHONE_TODAY} and {CANDIDATE!r}")
    ap.add_argument("--note", default="", help="one line for the top of phone_comparison.md")
    a = ap.parse_args()
    models = {}
    if not a.skip_baselines:
        models["YOLO11m (COCO, phone today)"] = (W / "yolo11m.pt", "coco")
        models["YOLOv8m-oiv7 as-is"] = (W / "yolov8m-oiv7.pt", "oi")
    if a.everyday:
        models["Everyday (ours)"] = (Path(a.everyday), "ours")
    if a.o365:
        models[f"{a.o365.split('/')[-1]} (Objects365, HF)"] = (a.o365, "o365")
    for s in a.coreml:
        title, path, labels = coreml_arg(s)
        models[title] = ((path, labels), "coreml")
    RESULTS.mkdir(exist_ok=True)
    out_path = RESULTS / f"eval{a.tag}.json"
    results = json.loads(out_path.read_text()) if out_path.exists() else {}
    if models:
        lvis_scored = lvis_scored_classes()
        sets = {"test": (load_split("test"), None), "test_lvis": (load_split("test_lvis"), lvis_scored)}
    lvis_only = {CID[n] for n in LVIS_ONLY}
    for title, (w, kind) in models.items():
        t0 = time.time()
        if kind == "coreml":
            path, labels = w
            model = CoreMLDetector(path, labels)
            check = label_check(model)
            results[title] = {"weights": path.name,
                              "runtime": "Core ML, CPU_AND_NE, stretched to 640x640 (.scaleFill), "
                                         f"NMS iou {PHONE_IOU} conf 0.001, arg-max label, max 300 boxes"} | model.info
            results[title]["label_check"] = check
            print(f"{title}: {check['labels_mapped']} of {len(model.names)} labels map to our classes; "
                  f"classes with no label: {check['classes_without_label'] or 'none'}", flush=True)
        else:
            model = HFDetector(w) if kind == "o365" else YOLO(str(w))
            results[title] = {"weights": str(w if isinstance(w, str) else w.name)}
        conf_all: dict[str, Counter] = defaultdict(Counter)
        for split, (items, scored) in sets.items():
            preds = predict(model, kind, items)
            results[title][split] = score(items, preds, scored, lvis_only if split == "test_lvis" else None)
            for k, cnt in confusion(items, preds).items():
                conf_all[k].update(cnt)
            r = results[title][split]
            print(f"{title:32s} {split:9s} mAP50 {r['mAP50']:.3f} mAP50-95 {r['mAP50_95']:.3f} "
                  f"P@0.4 {r['phone'].get('precision')} R@0.4 {r['phone'].get('recall')} ({r.get('n_classes')} classes)",
                  flush=True)
        results[title]["confusion"] = {k: dict(v.most_common(6)) | {"_total": sum(v.values())} for k, v in conf_all.items()}
        if kind == "coreml":
            results[title]["predict_ms_per_image"] = round(model.seconds / max(1, model.images) * 1000, 2)
        results[title]["eval_seconds"] = round(time.time() - t0, 1)
        print(json.dumps(results[title]["confusion"], indent=1), flush=True)
        out_path.write_text(json.dumps(results, indent=1))
        del model
    if a.phone_report:
        md = RESULTS / "phone_comparison.md"
        md.write_text(phone_report(results, a.note))
        print("wrote", md, flush=True)


if __name__ == "__main__":
    main()
