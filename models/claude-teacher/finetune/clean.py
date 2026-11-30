"""Round 1, step 1: clean Claude's free-text labels into a small class list the phone model already knows.

    python3 models/claude-teacher/finetune/clean.py            # -> data/ft1/ (data.yaml, images/ symlinks, labels/)

Claude named 922 different things in 300 photos, most with 1-3 boxes. Three steps:
  1. MERGE near-synonyms into one canonical name (the explicit table below; every merge is a name that a blind
     user would want spoken the same way, e.g. "upper cabinet" / "wall cabinet" -> "cabinet", "suv" -> "car").
     Parts of a thing ("cabinet door", "faucet handle", "car window") are NOT merged into the thing: their boxes
     cover only the part, so merging would teach wrong boxes.
  2. Every canonical name is a label of YOLOE-Blinder's 1,360-name vocabulary (export/yoloe_labels.json), so
     the fine-tune trains the phone's own text prompts and the full vocabulary can be fused back afterwards.
     Where Claude's word is not in the vocabulary, the closest vocabulary name is used and the table says so
     (bookshelf -> "bookcase", number plate -> "license plate", van -> "minivan", picture frame -> "painting").
     Names with no sensible vocabulary name (building, house, roof rack, computer tower...) are dropped.
  3. KEEP classes with >= MIN_TRAIN boxes in the TRAIN split (val/test counts are never used to choose).
Boxes of dropped names are removed from the label files (they become unlabelled background, which is what
they already are for every other name Claude did not say).

EVAL_ALIASES: extra vocabulary labels that mean the same class when SCORING the 1,360-name model (it has
"tv" and "television", "couch" and "sofa"...). Used only by evaluate.py; training uses one name per class.
"""

from __future__ import annotations

import collections
import json
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
TEACHER = HERE.parent
SRC = TEACHER / "data" / "dataset"
OUT = TEACHER / "data" / "ft1"
VOCAB_LABELS = TEACHER.parent / "apple-detection" / "export" / "yoloe_labels.json"
MIN_TRAIN = 8

# canonical (a YOLOE-Blinder vocabulary label) -> Claude's names merged into it
MERGE: dict[str, list[str]] = {
    "person": ["person"],
    "car": ["car", "suv", "taxi", "sedan", "hatchback"],  # all spoken as "car"
    "minivan": ["van", "minivan"],  # vocabulary has no plain "van"; minivan is the nearest label
    "truck": ["truck", "pickup truck", "fire truck"],
    "bus": ["bus", "double-decker bus"],
    "bicycle": ["bicycle"],
    "wheel": ["wheel", "tire", "car wheel"],  # a car's wheel/tyre box is the same box
    "license plate": ["license plate", "number plate"],
    "window": ["window", "glass block window", "stained glass window"],
    "window blinds": ["window blind", "window blinds"],
    "curtain": ["curtain"],
    "door": ["door", "glass door", "sliding door"],
    "door handle": ["door handle", "door knob", "doorknob"],
    "book": ["book", "stack of books"],
    "bookcase": ["bookshelf", "bookcase"],  # vocabulary (LVIS) word
    "shelf": ["shelf", "shelving unit", "mobile shelving unit", "wire shelf"],
    "cabinet": ["cabinet", "wall cabinet", "upper cabinet", "lower cabinet", "base cabinet", "kitchen cabinet",
                "drawer cabinet", "display cabinet", "glass cabinet", "glass-door cabinet", "vanity cabinet",
                "storage cabinet"],
    "drawer": ["drawer", "storage drawer", "base cabinet drawer"],
    "chair": ["chair", "office chair", "dining chair", "folding chair", "metal chair", "plastic chair",
              "patio chair"],  # an office chair is spoken as a chair
    "armchair": ["armchair", "lounge chair"],
    "stool": ["stool", "bar stool"],
    "sofa": ["sofa", "couch"],
    "table": ["table", "dining table", "side table", "coffee table", "round table", "patio table",
              "display table"],
    "nightstand": ["nightstand", "bedside table"],
    "desk": ["desk", "computer desk"],
    "counter": ["counter", "countertop", "kitchen counter", "checkout counter", "display counter",
                "vanity counter"],
    "bed": ["bed", "hospital bed"],
    "pillow": ["pillow", "throw pillow", "cushion", "bolster pillow"],
    "rug": ["rug", "carpet", "floor mat"],
    "ceiling light": ["ceiling light", "recessed ceiling light", "recessed light", "track light",
                      "fluorescent light fixture", "pendant lamp", "hanging lamp"],
    "lamp": ["lamp", "wall lamp", "wall light", "wall sconce", "table lamp", "desk lamp", "floor lamp"],
    "streetlight": ["street light", "street lamp", "lamp post", "light pole", "streetlight"],
    "computer monitor": ["computer monitor", "monitor"],
    "television": ["television", "tv"],
    "keyboard": ["keyboard"],
    "computer mouse": ["computer mouse"],
    "laptop": ["laptop"],
    "printer": ["printer"],
    "speaker": ["speaker", "floor speaker"],
    "light switch": ["light switch"],
    "power socket": ["electrical outlet", "electrical socket", "power outlet", "wall socket", "wall outlet",
                     "power socket"],
    "sink": ["sink", "kitchen sink", "bathroom sink"],
    "faucet": ["faucet", "tap", "kitchen faucet", "bath faucet"],
    "bathtub": ["bathtub", "jetted bathtub"],
    "toilet": ["toilet"],
    "towel": ["towel", "dish towel", "hand towel", "bath towel"],
    "soap dispenser": ["soap dispenser"],
    "mirror": ["mirror"],
    "bottle": ["bottle", "water bottle", "shampoo bottle", "sports drink bottle", "dish soap bottle",
               "conditioner bottle", "hand sanitizer bottle", "plastic bottle"],
    "cup": ["cup", "mug"],
    "bowl": ["bowl", "wooden bowl", "fruit bowl"],
    "plate": ["plate"],
    "vase": ["vase"],
    "potted plant": ["potted plant", "plant", "flowering plant", "planter"],
    "tree": ["tree", "palm tree"],
    "box": ["box", "storage box", "product box", "plastic storage box", "styrofoam box", "cardboard box",
            "storage bin", "storage bag box"],
    "bag": ["bag", "plastic bag", "shopping bag", "shoulder bag"],
    "basket": ["basket", "wire basket", "shower caddy basket"],
    "trash can": ["trash can"],
    "range hood": ["range hood"],
    "painting": ["picture frame", "framed picture", "photo frame", "picture", "painting"],  # no "picture frame" label
    "poster": ["poster"],
    "sign": ["sign", "shop sign", "store sign", "neon sign", "illuminated sign"],
    "clock": ["clock", "wall clock", "alarm clock"],
    "handrail": ["handrail", "stair railing", "grab bar"],
    "ladder": ["ladder", "step ladder"],
    "eyeglasses": ["eyeglasses", "glasses"],
    "glove": ["glove", "medical glove"],
    "shoe": ["shoe"],
    "air conditioner": ["air conditioner", "air conditioner unit"],
    "flag": ["flag", "flag banner"],
    "microphone": ["microphone"],
    "pen": ["pen"],
    "dishwasher": ["dishwasher"],
    "locker": ["locker"],
}

# extra vocabulary labels that count as the class when scoring the 1,360-name model
EVAL_ALIASES: dict[str, list[str]] = {
    "car": ["convertible car"],
    "minivan": ["camper van"],
    "truck": ["pickup truck", "garbage truck", "tow truck", "semi truck"],
    "window": [],
    "door": ["open door", "sliding door", "glass door"],
    "door handle": ["doorknob"],
    "cabinet": ["file cabinet"],
    "chair": ["office chair", "folding chair", "highchair"],
    "stool": ["step stool", "footstool"],
    "sofa": ["couch"],
    "table": ["dining table", "coffee table", "kitchen table"],
    "counter": ["kitchen counter"],
    "pillow": ["cushion"],
    "rug": ["carpet", "doormat"],
    "lamp": ["table lamp", "floor lamp", "bedside lamp"],
    "streetlight": ["lamppost"],
    "television": ["tv"],
    "computer mouse": ["mouse"],
    "power socket": ["wall socket"],
    "sink": ["kitchen sink"],
    "faucet": ["water faucet"],
    "towel": ["hand towel"],
    "bottle": ["water bottle", "plastic bottle", "spray bottle", "wine bottle", "beer bottle"],
    "cup": ["mug"],
    "potted plant": ["plant"],
    "box": ["cardboard box"],
    "bag": ["plastic bag", "shopping bag", "shoulder bag", "tote bag", "grocery bag"],
    "sign": ["shop sign", "street sign", "signboard"],
    "clock": ["wall clock", "alarm clock"],
    "handrail": ["railing"],
    "ladder": ["stepladder"],
    "eyeglasses": ["glasses"],
}


def read_names(data_yaml: Path) -> dict[int, str]:
    names = {}
    for line in data_yaml.read_text().splitlines():
        m = re.match(r'\s+(\d+): "(.*)"$', line)
        if m:
            names[int(m.group(1))] = m.group(2)
    return names


def main() -> None:
    vocab = json.loads(VOCAB_LABELS.read_text())["labels"]
    vocab_set = set(vocab)
    bad = [c for c in MERGE if c not in vocab_set] + [a for v in EVAL_ALIASES.values() for a in v if a not in vocab_set]
    assert not bad, f"not YOLOE-Blinder labels: {bad}"
    alias = {}
    for canon, members in MERGE.items():
        for m in members:
            assert m not in alias, f"{m} merged twice"
            alias[m] = canon
    src_names = read_names(SRC / "data.yaml")

    # count boxes per canonical class per split
    counts: dict[str, collections.Counter] = {s: collections.Counter() for s in ("train", "val", "test")}
    raw_counts: dict[str, collections.Counter] = {s: collections.Counter() for s in ("train", "val", "test")}
    for split in counts:
        for f in (SRC / "labels" / split).glob("*.txt"):
            for line in f.read_text().splitlines():
                if line.strip():
                    n = src_names[int(line.split()[0])]
                    raw_counts[split][n] += 1
                    if n in alias:
                        counts[split][alias[n]] += 1
    kept = sorted([c for c in MERGE if counts["train"][c] >= MIN_TRAIN], key=lambda c: -counts["train"][c])
    index = {c: i for i, c in enumerate(kept)}

    # write the cleaned dataset: image symlinks + rewritten labels
    n_boxes = collections.Counter()
    for split in counts:
        (OUT / "images" / split).mkdir(parents=True, exist_ok=True)
        (OUT / "labels" / split).mkdir(parents=True, exist_ok=True)
        for img in sorted((SRC / "images" / split).iterdir()):
            link = OUT / "images" / split / img.name
            if not link.exists():
                link.symlink_to(img)
            lines = []
            lab = SRC / "labels" / split / (img.stem + ".txt")
            for line in (lab.read_text().splitlines() if lab.exists() else []):
                if not line.strip():
                    continue
                k, *box = line.split()
                canon = alias.get(src_names[int(k)])
                if canon in index:
                    lines.append(" ".join([str(index[canon]), *box]))
                    n_boxes[split] += 1
            (OUT / "labels" / split / (img.stem + ".txt")).write_text("\n".join(lines) + ("\n" if lines else ""))
    yaml = [f"# round-1 fine-tune set, written by models/claude-teacher/finetune/clean.py (do not edit)",
            f"path: {OUT}", "train: images/train", "val: images/val", "test: images/test   # held out",
            f"nc: {len(kept)}", "names:"] + [f'  {i}: "{c}"' for i, c in enumerate(kept)]
    (OUT / "data.yaml").write_text("\n".join(yaml) + "\n")

    covered = {s: sum(raw_counts[s][n] for n in alias if alias[n] in index) for s in counts}
    summary = {
        "min_train_boxes": MIN_TRAIN,
        "source_names": len(src_names),
        "names_merged_into_a_canonical": len(alias),
        "canonical_classes": len(MERGE),
        "kept_classes": len(kept),
        "boxes_total": {s: sum(raw_counts[s].values()) for s in counts},
        "boxes_kept": dict(n_boxes),
        "kept_share": {s: round(covered[s] / max(1, sum(raw_counts[s].values())), 3) for s in counts},
        "classes": [{"name": c, "train": counts["train"][c], "val": counts["val"][c], "test": counts["test"][c],
                     "merged": [m for m in MERGE[c] if any(raw_counts[s][m] for s in counts)]} for c in kept],
        "dropped_canonical": {c: counts["train"][c] for c in MERGE if c not in index},
        "eval_aliases": {c: EVAL_ALIASES.get(c, []) for c in kept},
    }
    (OUT / "classes_ft1.json").write_text(json.dumps(summary, indent=1) + "\n")
    print(f"{len(kept)} classes kept (>= {MIN_TRAIN} train boxes); boxes kept {dict(n_boxes)} of "
          f"{summary['boxes_total']}")
    for c in summary["classes"]:
        print(f"  {c['train']:4d} {c['val']:3d} {c['test']:3d}  {c['name']}  <- {', '.join(c['merged'])}")
    print("dropped (train boxes):", summary["dropped_canonical"])


if __name__ == "__main__":
    sys.exit(main())
