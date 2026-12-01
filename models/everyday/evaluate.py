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
"""

from __future__ import annotations

import argparse
import json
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
RESULTS = HERE / "results"
PHONE_CONF = 0.4
CONFUSION = ["wallet", "headphones", "sculpture", "mobile phone", "key"]
CID = {n: i for i, n in enumerate(NAMES)}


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
    d = json.loads(LVIS_VAL.read_text())
    by_name = {c["name"]: c["id"] for c in d["categories"]}
    cat_to_cls = {by_name[n]: CID[label] for label, (_, lv, _) in CLASSES.items() for n in lv if n in by_name}
    out = {}
    for im in d["images"]:
        stem = "lvisval_" + im["coco_url"].rsplit("/", 1)[-1][:-4]
        out[stem] = {cat_to_cls[c] for c in im.get("neg_category_ids", []) if c in cat_to_cls}
    return out


def predict(model: YOLO, kind: str, items, conf: float = 0.001):
    """-> list of (boxes xyxy normalized [N,4], conf [N], our cls [N], raw names list) per image."""
    mp = mapping_for(model.names, kind)
    out = []
    for i in range(0, len(items), 16):
        batch = [str(p) for p, _ in items[i:i + 16]]
        for r in model.predict(batch, conf=conf, iou=0.6, imgsz=640, max_det=300, verbose=False, device="mps",
                               half=False):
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


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--everyday", default=None, help="trained weights (.pt) to include")
    ap.add_argument("--skip-baselines", action="store_true")
    ap.add_argument("--tag", default="")
    ap.add_argument("--o365", default=None, help="HF repo of an Objects365 detector, e.g. ustc-community/dfine-medium-obj365")
    a = ap.parse_args()
    models = {}
    if not a.skip_baselines:
        models["YOLO11m (COCO, phone today)"] = (W / "yolo11m.pt", "coco")
        models["YOLOv8m-oiv7 as-is"] = (W / "yolov8m-oiv7.pt", "oi")
    if a.everyday:
        models["Everyday (ours)"] = (Path(a.everyday), "ours")
    if a.o365:
        models[f"{a.o365.split('/')[-1]} (Objects365, HF)"] = (a.o365, "o365")
    lvis_scored = lvis_scored_classes()
    sets = {"test": (load_split("test"), None), "test_lvis": (load_split("test_lvis"), lvis_scored)}
    lvis_only = {CID[n] for n in ["wallet", "key", "headphones", "sculpture", "mobile phone", "bench", "scissors",
                                  "remote control", "towel", "toilet paper", "stop sign"]}
    RESULTS.mkdir(exist_ok=True)
    out_path = RESULTS / f"eval{a.tag}.json"
    results = json.loads(out_path.read_text()) if out_path.exists() else {}
    for title, (w, kind) in models.items():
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
        print(json.dumps(results[title]["confusion"], indent=1), flush=True)
        out_path.write_text(json.dumps(results, indent=1))


if __name__ == "__main__":
    main()
