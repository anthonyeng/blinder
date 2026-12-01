"""Which of the phone's three detectors owns each Everyday class: the routing table the iPhone app reads.

The phone runs three Core ML detectors (ios-app/Blinder/Detection/ItemDetector.swift): YOLO11 (COCO, every
detection frame), Everyday (our 80 classes) and YOLOE-Blinder (1,360 names), both on the slower frames. Each is
best on different classes, so for every Everyday class one model "owns" it: the phone keeps that class's boxes
from the owner only.

Owner = best AP50 on the **val** split (never the test splits), ties to YOLO11, then Everyday:
    val         829 Open Images photos (every class scored, as `test`) + 299 LVIS v1 *train* photos, scored
                with LVIS's federated rule: on a photo only the classes LVIS verified there (a box, or listed
                in the image's neg_category_ids, read from data/raw/lvis_v1_train.json.zip), as evaluate.py
                scores test_lvis.
A model can own a class only if the phone can name that class from its labels (YOLO11's "wine glass" has no
vocabulary id, so the phone drops it). Then on test / test_lvis (scored exactly as evaluate.py does), mAP50 of:
    phone today   YOLO11 for the classes it names, YOLOE for the rest (the app before Everyday);
    Everyday      alone;
    routed        per class, the val-chosen owner's AP.

Models run as on the phone, through evaluate.py's Core ML path (CPU + Neural Engine, never the GPU). Results are
cached per model by the hash of its weights (results/eval-routing.json), so after a new Everyday export only
Everyday is evaluated again (~2 min):

    uv run --project ../door-yolo python routing.py
    uv run --project ../door-yolo python routing.py --everyday /path/to/Everyday.mlpackage

Writes ios-app/Blinder/Resources/detector_routing.json (vocabulary id -> "yolo11" | "everyday" | "yoloe",
"_about", and "_aliases": the ids YOLO11 / YOLOE send for one of our classes under another name, e.g. YOLOE's
"armchair" -> "chair") and results/routing.md.
"""

from __future__ import annotations

import argparse
import json
import re
import time
import unicodedata
import zipfile
from pathlib import Path

import numpy as np

from classes import CLASSES, NAMES
from evaluate import (CID, DATA, LVIS_ONLY, RESULTS, CoreMLDetector, _package_id, coreml_names, load_split,
                      lvis_scored_classes, predict, score)

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
EXPORT = HERE.parent / "apple-detection" / "export"
LVIS_TRAIN_ZIP = DATA / "raw" / "lvis_v1_train.json.zip"
VAL_LVIS_NEG = DATA / "val_lvis_neg.json"  # cache: val's LVIS photo -> negative classes
CACHE = RESULTS / "eval-routing.json"
APP_JSON = REPO / "ios-app" / "Blinder" / "Resources" / "detector_routing.json"
REPORT = RESULTS / "routing.md"
VOCABULARY = REPO / "shared" / "vocabulary.json"
YOLO11_ALIASES = {"aeroplane": "airplane", "motorbike": "motorcycle", "sofa": "couch", "tvmonitor": "tv",
                  "diningtable": "dining table", "pottedplant": "potted plant"}  # Vocabulary.yoloAliases

MODELS = ("yolo11", "everyday", "yoloe")  # also the tie order
TITLE = {"yolo11": "YOLO11", "everyday": "Everyday", "yoloe": "YOLOE"}
SPLITS = ("val", "test", "test_lvis")


# --------------------------------------------------------------------------- ids the phone sends


def snake_id(label: str) -> str:
    """OpenVocabulary.snakeID / translate_labels.snake_id."""
    folded = "".join(c for c in unicodedata.normalize("NFKD", label) if not unicodedata.combining(c))
    return re.sub(r"[^a-z0-9]+", "_", folded.lower()).strip("_")


def phone_id_fn(model: str, labels_json: Path | None):
    """label -> the id the app sends for it (None: the app drops that label)."""
    if model == "yolo11":  # Vocabulary.id(forYOLOLabel:)
        by_coco = {i["coco"]: i["id"] for i in json.loads(VOCABULARY.read_text())["items"] if i.get("coco")}
        return lambda label: by_coco.get(YOLO11_ALIASES.get(label, label))
    vocab = json.loads(labels_json.read_text())["vocab_id"]  # EverydayLabels / OpenVocabulary
    return lambda label: vocab.get(label) or snake_id(label)


def everyday_ids(labels_json: Path) -> dict[str, str]:
    """our class -> the id the app sends for it (everyday_labels.json)."""
    vocab = json.loads(labels_json.read_text())["vocab_id"]
    return {c: vocab.get(c) or snake_id(c) for c in NAMES}


# --------------------------------------------------------------------------- val's LVIS photos


def val_lvis_negatives(stems: set[str]) -> dict[str, set[int]]:
    """val's LVIS photos (LVIS v1 train images) -> our classes LVIS verified ABSENT there (neg_category_ids).

    The train JSON is 1.1 GB; its "images" array (36 MB) sits near the end, after the annotations, so the zip
    is streamed and only that tail is decoded. Cached in data/val_lvis_neg.json."""
    if VAL_LVIS_NEG.exists():
        cached = json.loads(VAL_LVIS_NEG.read_text())
        if stems <= set(cached):
            return {k: set(v) for k, v in cached.items() if k in stems}
    marker, tail, kept = b'"images": [', b"", None
    with zipfile.ZipFile(LVIS_TRAIN_ZIP) as z, z.open("lvis_v1_train.json") as f:
        while chunk := f.read(1 << 24):
            if kept is not None:
                kept.append(chunk)
                continue
            buf = tail + chunk
            i = buf.find(marker)
            if i >= 0:
                kept = [buf[i:]]
            tail = buf[-len(marker):]
    if kept is None:
        raise SystemExit(f"no images array in {LVIS_TRAIN_ZIP}")
    text = b"".join(kept).decode()
    del kept
    dec = json.JSONDecoder()
    images = dec.raw_decode(text, text.index("["))[0]
    cats = dec.raw_decode(text, text.index("[", text.index('"categories"')))[0]
    del text
    by_name = {c["name"]: c["id"] for c in cats}
    cat_to_cls = {by_name[n]: CID[label] for label, (_, lv, _) in CLASSES.items() for n in lv if n in by_name}
    out = {}
    for im in images:
        stem = "lvis_" + im["coco_url"].rsplit("/", 1)[-1][:-4]
        if stem in stems:
            out[stem] = sorted({cat_to_cls[c] for c in im.get("neg_category_ids", []) if c in cat_to_cls})
    missing = stems - set(out)
    if missing:
        raise SystemExit(f"{len(missing)} val LVIS photos are not in LVIS train, e.g. {sorted(missing)[:3]}")
    VAL_LVIS_NEG.write_text(json.dumps(out))
    return {k: set(v) for k, v in out.items()}


def splits() -> dict[str, tuple[list, dict | None, set[int] | None]]:
    """split -> (items, federated scored classes per photo or None, classes scored or None)."""
    val = load_split("val")
    lvis_stems = {p.stem for p, _ in val if p.stem.startswith("lvis_")}
    neg = val_lvis_negatives(lvis_stems)
    every = set(range(len(NAMES)))
    val_scored = {p.stem: (neg[p.stem] if p.stem in lvis_stems else every) for p, _ in val}
    return {"val": (val, val_scored, None),
            "test": (load_split("test"), None, None),
            "test_lvis": (load_split("test_lvis"), lvis_scored_classes(), {CID[n] for n in LVIS_ONLY})}


# --------------------------------------------------------------------------- evaluation (cached)


def evaluate_models(models: dict[str, tuple[Path, Path | None]], force: bool) -> dict:
    cache = json.loads(CACHE.read_text()) if CACHE.exists() else {}
    sets = None
    for key, (path, labels) in models.items():
        sha = _package_id(path)["sha256"]
        old = cache.get(key, {})
        if not force and old.get("sha256") == sha and all(s in old for s in SPLITS):
            print(f"{TITLE[key]}: cached results for weights {sha}", flush=True)
            continue
        if sets is None:
            sets = splits()
        t0 = time.time()
        model = CoreMLDetector(path, labels)  # CPU + Neural Engine
        rec = {"weights": str(path.relative_to(REPO)) if path.is_relative_to(REPO) else str(path),
               "labels": labels.name if labels else None, **model.info,
               "label_class": {model.names[i]: NAMES[c] for i, c in model.mapping.items()}}
        for split, (items, scored, only) in sets.items():
            rec[split] = score(items, predict(model, "coreml", items), scored, only)
            print(f"{TITLE[key]:8s} {split:9s} mAP50 {rec[split]['mAP50']:.3f} ({rec[split]['n_classes']} classes, "
                  f"{rec[split]['n_images']} photos)", flush=True)
        rec["eval_seconds"] = round(time.time() - t0, 1)
        cache[key] = rec
        CACHE.write_text(json.dumps(cache, indent=1))
        del model
    return cache


# --------------------------------------------------------------------------- routing


def phone_classes(key: str, rec: dict, labels: Path | None, ev_ids: dict[str, str]) -> tuple[set[str], dict, list]:
    """For one model: the classes the phone can name from its labels, the aliases (an id the phone sends ->
    the Everyday id of the class evaluate.py scores it as), and mismatches between the two."""
    pid = phone_id_fn(key, labels)
    ids = set(ev_ids.values())
    can, aliases, problems = set(), {}, []
    for label, cls in rec["label_class"].items():
        p, want = pid(label), ev_ids[cls]
        if p is None:
            problems.append(f"{TITLE[key]} \"{label}\" (scored as {cls}) has no id on the phone: dropped there")
        elif p == want:
            can.add(cls)
        elif p in ids:
            problems.append(f"{TITLE[key]} \"{label}\" is scored as {cls} but the phone sends `{p}`, another class")
        elif aliases.get(p, want) != want:
            problems.append(f"{TITLE[key]} id `{p}` would alias two classes: {aliases[p]}, {want}")
        else:
            aliases[p] = want
            can.add(cls)
    return can, aliases, problems


def choose(ap: dict[str, dict[str, float]], can: dict[str, set[str]], cls: str) -> str | None:
    """Best AP50 among the models the phone can take this class from; ties to YOLO11, then Everyday."""
    cand = [m for m in MODELS if cls in can[m] and cls in ap[m]]
    if not cand:
        return None
    return max(cand, key=lambda m: (ap[m][cls], -MODELS.index(m)))


def main() -> None:
    ap_ = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap_.add_argument("--yolo11", type=Path, default=EXPORT / "YOLO11.mlpackage")
    ap_.add_argument("--yoloe", type=Path, default=EXPORT / "YOLOE-Blinder.mlpackage")
    ap_.add_argument("--yoloe-labels", type=Path, default=EXPORT / "yoloe_labels.json")
    ap_.add_argument("--everyday", type=Path, default=EXPORT / "Everyday.mlpackage")
    ap_.add_argument("--everyday-labels", type=Path, default=EXPORT / "everyday_labels.json")
    ap_.add_argument("--force", action="store_true", help="evaluate every model again, ignoring the cache")
    ap_.add_argument("--note", default="", help="one line for the top of routing.md")
    a = ap_.parse_args()
    models = {"yolo11": (a.yolo11.resolve(), None), "everyday": (a.everyday.resolve(), a.everyday_labels.resolve()),
              "yoloe": (a.yoloe.resolve(), a.yoloe_labels.resolve())}
    RESULTS.mkdir(exist_ok=True)
    res = evaluate_models(models, a.force)

    ev_ids = everyday_ids(a.everyday_labels)
    assert len(set(ev_ids.values())) == len(NAMES), "two Everyday classes share an id"
    can, aliases, problems = {}, {}, []
    for m in MODELS:
        can[m], al, pr = phone_classes(m, res[m], models[m][1], ev_ids)
        problems += pr
        if m != "everyday":
            for p, want in al.items():
                if aliases.get(p, want) != want:
                    problems.append(f"id `{p}` aliases {aliases[p]} for one model and {want} for another")
                aliases.setdefault(p, want)
    ap = {s: {m: {c: v["AP50"] for c, v in res[m][s]["per_class"].items()} for m in MODELS} for s in SPLITS}
    gt = {s: {c: v["n_gt"] for c, v in res["everyday"][s]["per_class"].items()} for s in SPLITS}

    owner, no_val = {}, []
    for c in NAMES:
        o = choose(ap["val"], can, c)
        if o is None:  # no val boxes for it: YOLO11 if the phone gets it from YOLO11, else Everyday
            o = "yolo11" if c in can["yolo11"] else "everyday"
            no_val.append(c)
        owner[c] = o

    def phone_today(c: str) -> str:
        return "yolo11" if c in can["yolo11"] else "yoloe"

    rows = {}
    for s in ("test", "test_lvis", "val"):
        cls = list(gt[s])
        pick = {
            "YOLO11 alone": {c: "yolo11" for c in cls},
            "YOLOE alone": {c: "yoloe" for c in cls},
            "Everyday alone": {c: "everyday" for c in cls},
            "phone today (YOLO11, else YOLOE)": {c: phone_today(c) for c in cls},
            "routed (owner chosen on val)": {c: owner[c] for c in cls},
            "best per class on this split (optimistic)": {c: choose(ap[s], can, c) or "everyday" for c in cls},
        }
        rows[s] = {k: float(np.mean([ap[s][v[c]][c] for c in cls])) for k, v in pick.items()}

    # ---- the app's table
    counts = {m: sum(1 for o in owner.values() if o == m) for m in MODELS}
    sha = {m: res[m].get("sha256") for m in MODELS}
    about = (f"Which detector's boxes the phone keeps for each of the Everyday model's 80 classes (vocabulary id -> "
             f"yolo11 | everyday | yoloe): the best AP50 on the val split (829 Open Images + 299 LVIS photos, LVIS "
             f"scored federated), ties to YOLO11 then Everyday; written by models/everyday/routing.py on "
             f"{time.strftime('%Y-%m-%d %H:%M')} from Core ML exports YOLO11 {sha['yolo11']}, Everyday "
             f"{sha['everyday']} ({res['everyday'].get('weights_written', '?')}), YOLOE {sha['yoloe']} (sha256 of the "
             f"weights). Owners: YOLO11 {counts['yolo11']}, Everyday {counts['everyday']}, YOLOE {counts['yoloe']}. "
             f"_aliases: an id YOLO11 or YOLOE sends for one of these classes under another name -> that class's id "
             f"(ItemDetector routes it like the class). Scores: models/everyday/results/routing.md.")
    table = {"_about": about, **{ev_ids[c]: owner[c] for c in NAMES}, "_aliases": dict(sorted(aliases.items()))}
    APP_JSON.write_text(json.dumps(table, indent=1, ensure_ascii=False) + "\n")

    # ---- the report
    L = ["# Detector routing: which model owns each Everyday class", "",
         "Written by `routing.py`." + (f" {a.note}" if a.note else ""), "",
         "Models (Core ML, run as on the phone by evaluate.py: CPU + Neural Engine, photo stretched to 640x640, Apple "
         "NMS iou 0.45, arg-max label, conf 0.001 for AP):", ""]
    for m in MODELS:
        r = res[m]
        L.append(f"- {TITLE[m]}: `{r['weights']}`, weights written {r.get('weights_written', '?')} (sha256 "
                 f"{r.get('sha256', '?')}); the phone can name {len(can[m])} of the 80 classes from it")
    L += ["", "**Owner** of a class = the best AP50 on **val** among the models the phone can take the class from "
          "(ties: YOLO11, then Everyday). val = 829 Open Images photos (every class scored) + 299 LVIS v1 train "
          "photos scored federated (a class counts on a photo only if LVIS verified it present or absent there, "
          "`neg_category_ids`). test and test_lvis are never looked at for the choice; they are scored exactly as "
          "`evaluate.py` scores them (test: 1,238 Open Images photos; test_lvis: 1,863 LVIS val photos, 11 classes, "
          "federated).", "",
          f"Owners: **YOLO11 {counts['yolo11']}, Everyday {counts['everyday']}, YOLOE {counts['yoloe']}** "
          f"(of 80).", "",
          "**Routed** score of a class = its owner's AP50 there; **phone today** = YOLO11's AP for the classes the "
          "phone gets from YOLO11, YOLOE's for the rest (the app before Everyday). Both are per-class picks, not a "
          "run of the merged output: the phone's cross-model dedupe (IoU >= 0.7) and YOLOE's name on another "
          "model's box are not modelled. The last row picks the best model per class on the scored split itself, "
          "so it is optimistic (an upper bound for routing).", "",
          "## mAP50", "", "| | test | test_lvis | val |", "|---|---:|---:|---:|"]
    n = {s: len(gt[s]) for s in rows}
    for k in rows["test"]:
        L.append(f"| {k} | {rows['test'][k]:.3f} | {rows['test_lvis'][k]:.3f} | {rows['val'][k]:.3f} |")
    L.append(f"\nClasses with boxes: test {n['test']}, test_lvis {n['test_lvis']}, val {n['val']}.")
    if no_val:
        L.append(f"No val boxes (owner by the tie order): {', '.join(no_val)}.")
    L += ["", "## Per class", "",
          "AP50; `-` = the phone cannot take that class from the model; **bold** = owner.", "",
          "| class | id | owner | val boxes | val YOLO11 | val Everyday | val YOLOE | test YOLO11 | test Everyday | "
          "test YOLOE | test routed - today |", "|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|"]
    for c in NAMES:
        def cell(s: str, m: str) -> str:
            if c not in can[m]:
                return "-"
            if c not in ap[s][m]:
                return ""
            v = f"{ap[s][m][c]:.3f}"
            return f"**{v}**" if (s == "val" and m == owner[c]) else v
        d = (f"{ap['test'][owner[c]][c] - ap['test'][phone_today(c)][c]:+.3f}" if c in gt["test"] else "")
        L.append(f"| {c} | `{ev_ids[c]}` | {TITLE[owner[c]]} | {gt['val'].get(c, 0)} | "
                 + " | ".join(cell("val", m) for m in MODELS) + " | "
                 + " | ".join(cell("test", m) for m in MODELS) + f" | {d} |")
    L += ["", "## test_lvis per class", "", "| class | boxes | owner | YOLO11 | Everyday | YOLOE | routed | today |",
          "|---|---:|---|---:|---:|---:|---:|---:|"]
    for c in gt["test_lvis"]:
        v = {m: ap["test_lvis"][m][c] for m in MODELS}
        L.append(f"| {c} | {gt['test_lvis'][c]} | {TITLE[owner[c]]} | " + " | ".join(
            ("-" if c not in can[m] else f"{v[m]:.3f}") for m in MODELS)
            + f" | {v[owner[c]]:.3f} | {v[phone_today(c)]:.3f} |")
    L += ["", "## Ids", "",
          f"The phone routes a box by the id it sends. {len(aliases)} ids that YOLO11 or YOLOE send for one of these "
          "classes under another name (YOLOE's `armchair`, `desk`, `mug`…) go in `_aliases` and are routed as that "
          "class, as evaluate.py scores them.", ""]
    L += [f"- {p}" for p in problems] or ["- every label evaluate.py scores maps to the same class on the phone"]
    REPORT.write_text("\n".join(L) + "\n")
    print(f"owners: {counts}")
    for s in ("test", "test_lvis"):
        print(s, {k: round(v, 3) for k, v in rows[s].items()})
    print("wrote", APP_JSON.relative_to(REPO), "and", REPORT.relative_to(REPO))


if __name__ == "__main__":
    main()
