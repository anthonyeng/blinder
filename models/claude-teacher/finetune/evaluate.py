"""Round 1: score Core ML detectors on the held-out TEST photos of data/ft1 (the cleaned classes).

    PY="uv run --project ../door-yolo --no-sync --with scikit-learn --with pycocotools --with lvis \
        --with 'clip @ git+https://github.com/ultralytics/CLIP.git' python"      # from models/apple-detection
    $PY ../claude-teacher/finetune/evaluate.py predict --model export/YOLOE-Blinder.mlpackage --tag before_yoloe
    $PY ../claude-teacher/finetune/evaluate.py predict --model export/YOLO11.mlpackage --tag before_yolo11
    $PY ../claude-teacher/finetune/evaluate.py report --tags before_yoloe,before_yolo11,after_yoloe

How the phone runs them: Core ML (Neural Engine allowed), photo stretched to 640x640 (Vision .scaleFill),
iouThreshold 0.45, every box read as its arg-max label. Predictions are kept down to confidence 0.001 for mAP.

Scoring:
  - Each model label is mapped to a round-1 class: the class's own vocabulary name, plus clean.EVAL_ALIASES
    for the 1,360-name model ("tv" -> television) or the COCO name for YOLO11 ("dining table" -> table).
    Detections with any other label are ignored. After mapping, same-class boxes with IoU >= 0.7 are merged
    (higher score kept), as the app merges near-duplicates.
  - Classes scored = classes with >= 1 box in the split. AP is COCO-style: greedy match in score order to the
    best unmatched ground-truth box, 101-point interpolated precision; mAP@0.5 and mAP@0.5:0.95 (mean over
    IoU 0.50..0.95) are the mean over scored classes. P / R at the phone's 0.4 are pooled over all boxes of
    the scored classes (IoU 0.5).
  - 95% range: 2,000 bootstrap resamples of the photos (same resample for every model, so the before/after
    difference is paired).
Ground truth is Claude-named + YOLOE-boxed + Claude-verified, and incomplete: an object Claude did not name is
not labelled, so a correct detection of it counts as a false positive. Precision is a lower bound.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import clean  # noqa: E402

FT1 = clean.OUT
EVAL_DIR = FT1 / "eval"
PHONE_CONF, LOW_CONF, IOU_NMS, MERGE_IOU = 0.4, 0.001, 0.45, 0.7
THRESHOLDS = np.linspace(0.5, 0.95, 10)
YOLO11_MAP = {  # COCO name -> round-1 class (exact same thing only)
    "person": "person", "bicycle": "bicycle", "car": "car", "bus": "bus", "truck": "truck", "bottle": "bottle",
    "cup": "cup", "bowl": "bowl", "chair": "chair", "potted plant": "potted plant", "bed": "bed",
    "dining table": "table", "tv": "television", "mouse": "computer mouse", "keyboard": "keyboard",
    "sink": "sink", "book": "book", "clock": "clock", "vase": "vase", "couch": "sofa", "toilet": "toilet",
    "laptop": "laptop",
}


def classes() -> list[str]:
    names = []
    for line in (FT1 / "data.yaml").read_text().splitlines():
        if line.startswith("  ") and ": " in line:
            names.append(line.split(": ", 1)[1].strip('"'))
    return names


def ground_truth(split: str) -> dict[str, list[tuple[int, list[float]]]]:
    """image stem -> [(class index, [x1, y1, x2, y2] normalised)]"""
    gt = {}
    for img in sorted((FT1 / "images" / split).iterdir()):
        rows = []
        lab = FT1 / "labels" / split / (img.stem + ".txt")
        for line in lab.read_text().splitlines() if lab.exists() else []:
            k, cx, cy, w, h = line.split()
            cx, cy, w, h = map(float, (cx, cy, w, h))
            rows.append((int(k), [cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2]))
        gt[img.stem] = rows
    return gt


# --------------------------------------------------------------------------- predict
def predict(model_path: Path, tag: str, split: str) -> None:
    import coremltools as ct
    from PIL import Image

    model = ct.models.MLModel(str(model_path), compute_units=ct.ComputeUnit.ALL)
    spec = model.get_spec()
    inp = spec.description.input[0]
    w_in, h_in = inp.type.imageType.width, inp.type.imageType.height
    labels = list(spec.pipeline.models[-1].nonMaximumSuppression.stringClassLabels.vector)
    out = {"model": str(model_path), "labels": labels, "split": split, "images": {}}
    for img in sorted((FT1 / "images" / split).iterdir()):
        photo = Image.open(img).convert("RGB").resize((w_in, h_in), Image.BILINEAR)
        res = model.predict({inp.name: photo, "iouThreshold": IOU_NMS, "confidenceThreshold": LOW_CONF})
        scores, coords = np.asarray(res["confidence"]), np.asarray(res["coordinates"])
        dets = []
        for row, (cx, cy, w, h) in zip(scores, coords, strict=True):
            j = int(np.argmax(row))
            if float(row[j]) >= LOW_CONF:
                dets.append([labels[j], round(float(row[j]), 5),
                             *[round(float(v), 5) for v in (cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2)]])
        out["images"][img.stem] = dets
    EVAL_DIR.mkdir(parents=True, exist_ok=True)
    path = EVAL_DIR / f"{tag}_{split}.json"
    path.write_text(json.dumps(out))
    n = sum(len(v) for v in out["images"].values())
    print(f"{tag}: {len(labels)} labels, {n} detections >= {LOW_CONF} on {len(out['images'])} {split} photos -> {path}")


# --------------------------------------------------------------------------- scoring
def iou(a: list[float], b: np.ndarray) -> np.ndarray:
    x1, y1 = np.maximum(a[0], b[:, 0]), np.maximum(a[1], b[:, 1])
    x2, y2 = np.minimum(a[2], b[:, 2]), np.minimum(a[3], b[:, 3])
    inter = np.clip(x2 - x1, 0, None) * np.clip(y2 - y1, 0, None)
    area = lambda r: (r[..., 2] - r[..., 0]) * (r[..., 3] - r[..., 1])  # noqa: E731
    return inter / (area(np.asarray(a)) + area(b) - inter + 1e-12)


def label_map(labels: list[str], names: list[str]) -> dict[str, int]:
    idx = {n: i for i, n in enumerate(names)}
    if len(labels) == 80 and "dining table" in labels:  # YOLO11 (COCO)
        return {lab: idx[c] for lab, c in YOLO11_MAP.items() if c in idx and lab in labels}
    m = {n: i for i, n in enumerate(names) if n in labels}
    for c, aliases in clean.EVAL_ALIASES.items():
        for a in aliases:
            if c in idx and a in labels:
                m[a] = idx[c]
    return m


def per_image_matches(pred: dict, gt: dict, names: list[str]):
    """-> (scorable class set, per image: {class: (scores[], tp[n_det, n_thr], n_gt)})"""
    lm = label_map(pred["labels"], names)
    table = {}
    for stem, gts in gt.items():
        by_class: dict[int, list] = {}
        for lab, s, *box in pred["images"].get(stem, []):
            if lab in lm:
                by_class.setdefault(lm[lab], []).append((s, box))
        gt_by: dict[int, list] = {}
        for k, box in gts:
            gt_by.setdefault(k, []).append(box)
        cell = {}
        for k in set(by_class) | set(gt_by):
            dets = sorted(by_class.get(k, []), key=lambda d: -d[0])
            kept: list = []  # app-style merge of same-class near-duplicates
            for s, box in dets:
                if not kept or iou(box, np.array([b for _, b in kept])).max() < MERGE_IOU:
                    kept.append((s, box))
            g = np.array(gt_by.get(k, []), dtype=float).reshape(-1, 4)
            tp = np.zeros((len(kept), len(THRESHOLDS)), dtype=bool)
            for t, thr in enumerate(THRESHOLDS):
                used = np.zeros(len(g), dtype=bool)
                for d, (_, box) in enumerate(kept):
                    if not len(g):
                        break
                    ious = np.where(used, -1.0, iou(box, g))
                    j = int(np.argmax(ious))
                    if ious[j] >= thr:
                        used[j] = True
                        tp[d, t] = True
            cell[k] = (np.array([s for s, _ in kept]), tp, len(g))
        table[stem] = cell
    return set(lm.values()), table


def ap101(scores: np.ndarray, tp: np.ndarray, n_gt: int) -> np.ndarray:
    """COCO 101-point AP for each threshold column of tp."""
    if n_gt == 0:
        return np.full(tp.shape[1], np.nan)
    if len(scores) == 0:
        return np.zeros(tp.shape[1])
    order = np.argsort(-scores, kind="mergesort")
    tp = tp[order]
    ctp = np.cumsum(tp, axis=0)
    cfp = np.cumsum(~tp, axis=0)
    rec = ctp / n_gt
    prec = ctp / (ctp + cfp)
    out = np.zeros(tp.shape[1])
    rs = np.linspace(0, 1, 101)
    for t in range(tp.shape[1]):
        p = np.maximum.accumulate(prec[::-1, t])[::-1]
        ii = np.searchsorted(rec[:, t], rs, side="left")
        out[t] = np.where(ii < len(p), p[np.minimum(ii, len(p) - 1)], 0).mean()
    return out


def metrics(table: dict, stems: list[str], classes_scored: list[int]) -> dict:
    per = {}
    tp_all = det_all = gt_all = 0
    for k in classes_scored:
        sc, tp, ng = [], [], 0
        for s in stems:
            c = table[s].get(k)
            if c:
                sc.append(c[0])
                tp.append(c[1])
                ng += c[2]
        scores = np.concatenate(sc) if sc else np.zeros(0)
        tps = np.concatenate(tp) if tp else np.zeros((0, len(THRESHOLDS)), dtype=bool)
        ap = ap101(scores, tps, ng)
        hi = scores >= PHONE_CONF
        n_tp = int(tps[hi, 0].sum())
        per[k] = {"gt": ng, "ap50": ap[0], "ap50_95": float(np.mean(ap)), "tp@0.4": n_tp, "det@0.4": int(hi.sum())}
        tp_all += n_tp
        det_all += int(hi.sum())
        gt_all += ng
    valid = [k for k in classes_scored if per[k]["gt"] > 0]
    return {
        "map50": float(np.mean([per[k]["ap50"] for k in valid])) if valid else float("nan"),
        "map50_95": float(np.mean([per[k]["ap50_95"] for k in valid])) if valid else float("nan"),
        "precision@0.4": tp_all / det_all if det_all else float("nan"),
        "recall@0.4": tp_all / gt_all if gt_all else float("nan"),
        "classes": len(valid), "gt_boxes": gt_all, "per_class": per,
    }


def report(tags: list[str], split: str, n_boot: int, seed: int = 0) -> dict:
    names = classes()
    gt = ground_truth(split)
    stems = sorted(gt)
    present = sorted({k for rows in gt.values() for k, _ in rows})
    loaded = {t: json.loads((EVAL_DIR / f"{t}_{split}.json").read_text()) for t in tags}
    tables = {t: per_image_matches(loaded[t], gt, names) for t in tags}
    # subsets: every class the model can name, and the YOLO11-nameable subset (for a fair comparison)
    has_yolo11 = any(len(loaded[t]["labels"]) == 80 for t in tags)
    yolo_cls = {names.index(c) for c in YOLO11_MAP.values() if c in names} if has_yolo11 else set()
    subsets = {"all": [k for k in present if all(k in tables[t][0] or len(loaded[t]["labels"]) == 80 for t in tags)]}
    if yolo_cls:
        subsets["yolo11_classes"] = [k for k in present if k in yolo_cls]
    rng = np.random.default_rng(seed)
    boots = [list(rng.choice(stems, size=len(stems), replace=True)) for _ in range(n_boot)]
    out = {"split": split, "photos": len(stems), "names": names, "results": {}}
    for sub, cls in subsets.items():
        out["results"][sub] = {}
        for t in tags:
            if sub == "all" and len(loaded[t]["labels"]) == 80:
                continue  # YOLO11 cannot name most classes: only scored on its own subset
            cls_t = [k for k in cls if k in tables[t][0]]
            m = metrics(tables[t][1], stems, cls_t)
            bs = np.array([[metrics(tables[t][1], b, cls_t)[x] for x in ("map50", "map50_95", "precision@0.4",
                                                                           "recall@0.4")] for b in boots])
            m["ci95"] = {x: [float(np.nanpercentile(bs[:, i], 2.5)), float(np.nanpercentile(bs[:, i], 97.5))]
                         for i, x in enumerate(("map50", "map50_95", "precision@0.4", "recall@0.4"))}
            m["_boot"] = bs
            m["per_class"] = {names[k]: v for k, v in m["per_class"].items()}
            out["results"][sub][t] = m
        # paired differences against the first tag of the subset
        ts = list(out["results"][sub])
        for t in ts[1:]:
            d = out["results"][sub][t]["_boot"] - out["results"][sub][ts[0]]["_boot"]
            out["results"][sub][t]["diff_vs_" + ts[0]] = {
                x: {"point": out["results"][sub][t][x] - out["results"][sub][ts[0]][x],
                    "ci95": [float(np.nanpercentile(d[:, i], 2.5)), float(np.nanpercentile(d[:, i], 97.5))],
                    "share_of_resamples_better": float(np.nanmean(d[:, i] > 0))}
                for i, x in enumerate(("map50", "map50_95", "precision@0.4", "recall@0.4"))}
        for t in ts:
            del out["results"][sub][t]["_boot"]
    return out


def print_report(r: dict) -> None:
    f = lambda v: f"{100 * v:5.1f}"  # noqa: E731
    print(f"split {r['split']}, {r['photos']} photos")
    for sub, res in r["results"].items():
        print(f"\n[{sub}]")
        for t, m in res.items():
            ci = m["ci95"]
            print(f"  {t:18s} {m['classes']:2d} cls {m['gt_boxes']:3d} boxes | mAP50 {f(m['map50'])} "
                  f"[{f(ci['map50'][0])}-{f(ci['map50'][1])}] mAP50-95 {f(m['map50_95'])} "
                  f"[{f(ci['map50_95'][0])}-{f(ci['map50_95'][1])}] | @0.4 P {f(m['precision@0.4'])} "
                  f"R {f(m['recall@0.4'])}")
            for k, v in m.items():
                if k.startswith("diff_vs_"):
                    print("      " + k + ": " + ", ".join(
                        f"{x} {100 * d['point']:+.1f} [{100 * d['ci95'][0]:+.1f}, {100 * d['ci95'][1]:+.1f}] "
                        f"better in {100 * d['share_of_resamples_better']:.0f}%" for x, d in v.items()))
    sub = "all"
    ts = list(r["results"][sub])
    print(f"\nper class ({sub}): gt | " + " | ".join(f"{t} AP50 / AP50-95 / tp@0.4 of det@0.4" for t in ts))
    for c in r["results"][sub][ts[0]]["per_class"]:
        cells = []
        for t in ts:
            v = r["results"][sub][t]["per_class"].get(c)
            cells.append(f"{f(v['ap50'])} {f(v['ap50_95'])} {v['tp@0.4']:2d}/{v['det@0.4']:2d}" if v else "   -")
        print(f"  {c:18s} {r['results'][sub][ts[0]]['per_class'][c]['gt']:3d} | " + " | ".join(cells))


def selftest() -> None:
    """ground truth scored against itself -> AP 1; shifted boxes -> AP 0 at high IoU."""
    names = classes()
    gt = ground_truth("test")
    perfect = {"labels": names, "images": {s: [[names[k], 1.0, *b] for k, b in rows] for s, rows in gt.items()}}
    cls, table = per_image_matches(perfect, gt, names)
    m = metrics(table, sorted(gt), sorted({k for rows in gt.values() for k, _ in rows}))
    assert abs(m["map50"] - 1) < 1e-9 and abs(m["map50_95"] - 1) < 1e-9 and m["recall@0.4"] == 1, m
    print("selftest ok: ground truth as detections -> mAP 1.0")


def main() -> None:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("predict")
    p.add_argument("--model", required=True)
    p.add_argument("--tag", required=True)
    p.add_argument("--split", default="test")
    r = sub.add_parser("report")
    r.add_argument("--tags", required=True)
    r.add_argument("--split", default="test")
    r.add_argument("--boot", type=int, default=2000)
    r.add_argument("--out")
    sub.add_parser("selftest")
    a = ap.parse_args()
    if a.cmd == "predict":
        predict(Path(a.model), a.tag, a.split)
    elif a.cmd == "selftest":
        selftest()
    else:
        res = report(a.tags.split(","), a.split, a.boot)
        print_report(res)
        if a.out:
            Path(a.out).write_text(json.dumps(res, indent=1, default=float) + "\n")
            print("->", a.out)


if __name__ == "__main__":
    main()
