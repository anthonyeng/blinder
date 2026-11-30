"""YOLOE-Blinder: one offline Core ML detector for 1,300+ object names (Ultralytics YOLOE, text-prompted).

YOLOE is YOLO11 with a text-aligned class head: `set_classes(names, get_text_pe(names))` runs the MobileCLIP
text encoder ONCE on the Mac and fuses the resulting embeddings into the head's last 1x1 convolutions, so the
exported model is an ordinary fixed-class detector that knows exactly our list (no text encoder on the phone).

    # the env: models/door-yolo's (ultralytics 8.4.183, torch 2.7.1, coremltools 9) plus four extras that
    # YOLOE needs and door-yolo does not have: OpenAI CLIP's tokenizer package (`clip`, from
    # git+https://github.com/ultralytics/CLIP.git), scikit-learn (8-bit k-means), pycocotools, lvis.
    PY="uv run --project ../door-yolo --no-sync --with scikit-learn --with pycocotools --with lvis \
        --with 'clip @ git+https://github.com/ultralytics/CLIP.git' python"
    $PY yoloe_blinder.py vocab     # big_vocabulary.json (needs data/lvis_v1_val.json)
    $PY yoloe_blinder.py export    # weights/yoloe/*.mlpackage: YOLOE-11 s/m, fp16/int8, detection only
    $PY yoloe_blinder.py bench --pick yoloe-11m-int8   # export/yoloe_results.json + YOLOE-Blinder.mlpackage
    $PY yoloe_blinder.py look      # export/yoloe_qualitative.md: top detections on 20 door-yolo photos

Weights: yoloe-11{s,m}-seg.pt from github.com/ultralytics/assets/releases/tag/v8.3.0 in models/weights/yolo/;
the MobileCLIP text encoder (mobileclip_blt.ts, 600 MB, same release) is looked up in the working directory,
so `export` runs from models/weights/yolo/clip/.

Detection only. The released YOLOE checkpoints are segmentation models, and Ultralytics' Core ML export
only builds Apple's NMS pipeline (what Vision needs for VNRecognizedObjectObservation) for task "detect";
for "segment" it bakes NMS into the graph and outputs mask coefficients + prototypes. YOLOESegment is a
subclass of YOLOEDetect that only ADDS the mask branch (`proto`, `cv5`), so `detect_only()` turns the head
back into its parent class and deletes those two modules: the boxes and class scores are bit-for-bit the
same computation, the mask branch is simply not exported.

Test images: the 643 COCO val2017 images of compare_yolo11.py's "holdout" set (data/val2017), scored the
way the phone runs the model (Core ML, Neural Engine allowed, photo stretched to 640x640 = Vision's
.scaleFill, iouThreshold 0.45). Two scores:
  - COCO-80: every YOLOE name that IS a COCO class (or a Blinder name with that COCO label) is mapped to it,
    everything else is dropped; pycocotools COCOeval, like YOLO11m in yolo11_vs_yolov3.json.
    A second, looser mapping also counts obvious sub-kinds (armchair -> chair, puppy -> dog, minivan -> car).
  - LVIS: the official LVIS v1 val annotations (LVIS val images are COCO 2017 images) on the images that are
    both in the 643 and in LVIS val, with the lvis package's LVISEval, which applies LVIS's federated rules
    (a category is only scored on an image where it is verified present or verified absent; detections of
    not_exhaustive categories that hit no annotated box are ignored).
"""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import re
import shutil
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(HERE))
import compare_yolo11 as c11  # noqa: E402  (image sets, describe, COCO evaluation)

DATA = HERE / "data"
LVIS_JSON = DATA / "lvis_v1_val.json"
VOCAB_SRC = ROOT / "shared" / "vocabulary.json"
BIG_VOCAB = HERE / "big_vocabulary.json"
PT_DIR = HERE.parent / "weights" / "yolo"
CLIP_DIR = PT_DIR / "clip"  # mobileclip_blt.ts lives here (Ultralytics looks in the working directory)
CANDIDATES = HERE / "weights" / "yoloe"
EXPORT = HERE / "export"
CHOSEN = EXPORT / "YOLOE-Blinder.mlpackage"
LABELS_OUT = EXPORT / "yoloe_labels.json"
RESULTS_OUT = EXPORT / "yoloe_results.json"
LOOK_OUT = EXPORT / "yoloe_qualitative.md"
LOOK_IMAGES = HERE.parent / "door-yolo" / "data" / "images" / "val"
PHONE_CONF, LOW_CONF, IOU = 0.4, 0.001, 0.45

# --------------------------------------------------------------------------- vocabulary
# Everyday / blind-navigation names asked for explicitly, then a second list of everyday things that fill
# the class count up to a multiple of 80 (Ultralytics pads the Core ML class axis to a multiple of 80 to
# dodge an Apple NMS bug; real names are better than the dummy labels "1300", "1301"... it would add).
EXTRAS = [
    "phone charger", "power adapter", "power socket", "power strip", "light switch", "door handle", "door",
    "open door", "key", "keychain", "medicine box", "pill bottle", "blister pack", "banknote", "coin", "wallet",
    "eyeglasses", "white cane", "crosswalk", "curb", "pole", "stairs", "escalator", "elevator button", "ATM",
    "price tag", "shopping basket", "shopping cart", "trash can", "bench", "traffic light", "street sign",
    "shop sign", "exit sign", "bus stop", "scooter", "stroller", "wheelchair", "puddle", "hole",
    "construction barrier", "traffic cone",
]
FILLERS = [
    "handrail", "railing", "bollard", "doorbell", "sliding door", "glass door", "revolving door", "turnstile",
    "elevator door", "speed bump", "drain", "fire alarm", "smoke detector", "power bank", "USB cable",
    "earbuds", "smartwatch", "credit card", "ID card", "face mask", "tissue box", "toilet paper",
    "soap dispenser", "hand dryer", "hairbrush", "comb", "razor", "deodorant", "milk carton", "egg carton",
    "cereal box", "cardboard box", "parcel", "letter", "rug", "window blinds", "laundry basket",
    "kitchen counter", "cutting board", "lid", "food container", "lunch box", "cooking pot", "water glass",
    "coffee cup", "plastic bottle", "tin can", "glass jar", "fruit", "vegetable", "snack", "candy",
    "chocolate", "sign", "warning sign", "road sign", "information board", "map board", "ticket machine",
    "parking sign", "pedestrian signal", "tactile paving", "ramp", "step", "doormat", "fence", "gate",
    "garage door", "car door", "seat", "sofa chair", "office chair", "stool", "shelf", "cupboard",
    "drawer", "wardrobe", "nightstand", "bedside lamp", "ceiling light", "floor lamp", "ceiling fan",
    "remote", "TV remote", "game controller", "power cord", "extension cord", "router", "printer",
]

# LVIS names that read badly once the underscores go (or that become ambiguous without their parentheses)
LVIS_READABLE = {
    "cellular_telephone": "cell phone", "television_set": "television", "laptop_computer": "laptop",
    "microwave_oven": "microwave", "automatic_washer": "washing machine", "fireplug": "fire hydrant",
    "spectacles": "eyeglasses", "bow-tie": "bow tie", "baby_buggy": "stroller", "edible_corn": "corn",
    "jean": "jeans", "short_pants": "shorts", "underdrawers": "underpants", "cock": "rooster", "hog": "pig",
    "domestic_ass": "donkey", "baguet": "baguette", "cantaloup": "cantaloupe", "sherbert": "sherbet",
    "tux": "tuxedo", "pug-dog": "pug", "icecream": "ice cream", "saltshaker": "salt shaker",
    "barrow": "wheelbarrow", "bob": "fishing bobber", "cart": "horse cart", "chap": "chaps", "crape": "crepe",
    "gag": "mouth gag", "cincture": "waistband", "nut": "metal nut", "control": "control panel",
    "pad": "arm pad", "cover": "lid cover", "die": "dice", "card": "greeting card", "cast": "plaster cast",
    "Band_Aid": "band-aid", "Dixie_cup": "paper cup", "Sharpie": "Sharpie marker",
    "Rollerblade": "inline skate", "fume_hood": "range hood", "beeper": "pager", "atomizer": "spray bottle",
    "freshener": "air freshener", "igniter": "lighter", "puncher": "hole punch", "radio_receiver": "radio",
    "solar_array": "solar panel", "power_shovel": "excavator", "trailer_truck": "semi truck",
    "cabin_car": "caboose", "water_scooter": "jet ski", "hand_glass": "hand mirror", "wooden_leg": "peg leg",
    "bread-bin": "bread box", "breechcloth": "loincloth", "thermos_bottle": "thermos", "gargle": "mouthwash",
    "wall_socket": "wall socket", "mail_slot": "mail slot", "elevator_car": "elevator car",
    "Christmas_tree": "Christmas tree", "Ferris_wheel": "Ferris wheel", "French_toast": "French toast",
    "Tabasco_sauce": "Tabasco sauce", "CD_player": "CD player", "Bible": "Bible", "Lego": "Lego", "iPod": "iPod",
    "monitor_(computer_equipment) computer_monitor": "computer monitor",
    # parenthesised names: plain word when it is unambiguous, a natural synonym when not
    "arctic_(type_of_shoe)": "galosh", "bat_(animal)": "bat (animal)", "batter_(food)": "batter",
    "beef_(food)": "beef", "bow_(weapon)": "bow (weapon)", "bow_(decorative_ribbons)": "ribbon bow",
    "bus_(vehicle)": "bus", "cab_(taxi)": "taxi", "camper_(vehicle)": "camper van", "cap_(headwear)": "cap",
    "car_(automobile)": "car", "railcar_(part_of_a_train)": "railway car", "cayenne_(spice)": "cayenne pepper",
    "chicken_(animal)": "chicken", "chili_(vegetable)": "chili pepper", "crisp_(potato_chip)": "potato chip",
    "cleat_(for_securing_rope)": "rope cleat", "clippers_(for_plants)": "pruning shears",
    "cocoa_(beverage)": "hot chocolate", "convertible_(automobile)": "convertible car",
    "cooler_(for_food)": "cooler box", "cork_(bottle_plug)": "cork", "crab_(animal)": "crab",
    "cub_(animal)": "animal cub", "date_(fruit)": "date fruit", "drum_(musical_instrument)": "drum",
    "fig_(fruit)": "fig", "file_(tool)": "metal file", "fish_(food)": "fish (food)", "flip-flop_(sandal)": "flip-flop",
    "flipper_(footwear)": "swim fin", "football_(American)": "American football",
    "glass_(drink_container)": "drinking glass", "gondola_(boat)": "gondola", "headstall_(for_horses)": "headstall",
    "home_plate_(baseball)": "home plate", "iron_(for_clothing)": "clothes iron", "knocker_(on_a_door)": "door knocker",
    "lamb_(animal)": "lamb", "legging_(clothing)": "leggings", "speaker_(stero_equipment)": "speaker",
    "mailbox_(at_home)": "mailbox", "mat_(gym_equipment)": "gym mat", "mixer_(kitchen_tool)": "stand mixer",
    "mound_(baseball)": "pitcher's mound", "mouse_(computer_equipment)": "computer mouse",
    "nosebag_(for_animals)": "feedbag", "noseband_(for_animals)": "noseband", "octopus_(food)": "octopus (food)",
    "octopus_(animal)": "octopus", "orange_(fruit)": "orange", "overalls_(clothing)": "overalls",
    "pan_(for_cooking)": "cooking pan", "pan_(metal_container)": "metal pan", "parasail_(sports)": "parasail",
    "passenger_car_(part_of_a_train)": "passenger train car", "patty_(food)": "patty", "pea_(food)": "peas",
    "peeler_(tool_for_fruit_and_vegetables)": "vegetable peeler", "penny_(coin)": "penny",
    "pew_(church_bench)": "church pew", "pin_(non_jewelry)": "pin", "pita_(bread)": "pita bread",
    "pitcher_(vessel_for_liquid)": "pitcher", "plow_(farm_equipment)": "plow", "poker_(fire_stirring_tool)": "fire poker",
    "pop_(soda)": "soda", "postbox_(public)": "postbox", "projectile_(weapon)": "missile", "puffer_(fish)": "pufferfish",
    "ram_(animal)": "ram (animal)", "reamer_(juicer)": "juicer", "rib_(food)": "ribs",
    "router_(computer_equipment)": "wifi router", "runner_(carpet)": "carpet runner", "saddle_(on_an_animal)": "saddle",
    "salmon_(fish)": "salmon", "salmon_(food)": "salmon (food)", "sandal_(type_of_shoe)": "sandal",
    "scale_(measuring_instrument)": "scale", "shaver_(electric)": "electric shaver", "shredder_(for_paper)": "paper shredder",
    "sling_(bandage)": "arm sling", "slipper_(footwear)": "slipper", "sparkler_(fireworks)": "sparkler",
    "squid_(food)": "calamari", "stapler_(stapling_machine)": "stapler", "statue_(sculpture)": "statue",
    "steak_(food)": "steak", "stereo_(sound_system)": "stereo", "straw_(for_drinking)": "drinking straw",
    "sugarcane_(plant)": "sugarcane", "suit_(clothing)": "suit", "tank_(storage_vessel)": "storage tank",
    "tank_top_(clothing)": "tank top", "tape_(sticky_cloth_or_paper)": "tape", "tights_(clothing)": "tights",
    "toast_(food)": "toast", "tractor_(farm_equipment)": "tractor", "train_(railroad_vehicle)": "train",
    "triangle_(musical_instrument)": "triangle (instrument)", "truffle_(chocolate)": "chocolate truffle",
    "turkey_(food)": "turkey (food)", "turtleneck_(clothing)": "turtleneck", "window_box_(for_plants)": "window box",
    "blinder_(for_horses)": "horse blinder", "yoke_(animal_equipment)": "yoke",
}

# names that are the same thing as a shared/vocabulary.json id (beyond its own `en` and `coco` names)
SAME_AS_ID = {
    "phone charger": "charger", "power adapter": "charger", "key": "keys", "keychain": "keys",
    "medicine box": "medicine", "pill bottle": "medicine", "blister pack": "medicine", "banknote": "money",
    "money": "money", "eyeglasses": "glasses", "traffic cone": "cone", "construction barrier": "barrier",
    "television": "tv", "computer mouse": "mouse", "laptop": "laptop", "drinking glass": "glass",
    "washing machine": "washing_machine", "taxi": "taxi", "motor scooter": "motor_scooter", "sofa": "couch",
    "cell phone": "cell_phone", "refrigerator": "refrigerator", "potted plant": "potted_plant",
    "dining table": "dining_table", "remote": "remote", "TV remote": "remote", "tv": "tv", "headset": "headphones",
    "step": "step", "ramp": "ramp", "fence": "fence", "gate": "gate", "car door": "car_door", "cone": "cone",
    "stroller": "stroller", "trash can": "trash_can", "wall socket": None,
}

COCO_SAME = {  # YOLOE name -> COCO name, when it is the same class (besides the COCO names themselves)
    "television": "tv", "computer mouse": "mouse", "remote control": "remote", "sofa": "couch",
    "fire hydrant": "fire hydrant", "necktie": "tie", "ski": "skis", "wineglass": "wine glass",
    "doughnut": "donut", "hair dryer": "hair drier", "computer keyboard": "keyboard", "phone": "cell phone",
    "fridge": "refrigerator", "table": "dining table", "plant": "potted plant", "TV remote": "remote",
    "remote": "remote", "motorbike": "motorcycle",
}
COCO_KIND_OF = {  # looser: obvious sub-kinds of a COCO class (reported separately)
    "chair": ["armchair", "folding chair", "rocking chair", "highchair", "deck chair", "office chair", "sofa chair",
              "seat", "stool"],
    "car": ["police cruiser", "minivan", "jeep", "race car", "taxi", "limousine", "convertible car", "motor vehicle"],
    "truck": ["pickup truck", "garbage truck", "tow truck", "semi truck", "fire engine"],
    "bus": ["school bus"], "dog": ["puppy", "bulldog", "dalmatian", "shepherd dog", "pug"], "cat": ["kitten"],
    "cup": ["mug", "teacup", "paper cup", "coffee cup"], "bowl": ["soup bowl"],
    "motorcycle": ["dirt bike", "motor scooter", "motorbike"], "dining table": ["kitchen table", "coffee table", "desk"],
    "clock": ["wall clock", "alarm clock"],
    "sports ball": ["ball", "soccer ball", "tennis ball", "baseball", "basketball", "volleyball", "softball",
                    "beachball", "American football"],
    "bird": ["pigeon", "duck", "gull", "goose", "dove", "seabird", "parakeet", "parrot", "crow", "eagle"],
    "sink": ["kitchen sink", "washbasin"], "airplane": ["jet plane", "fighter jet", "seaplane"],
    "boat": ["yacht", "canoe", "kayak", "ferry", "cruise ship", "cargo ship", "passenger ship", "houseboat", "barge",
             "river boat", "dinghy", "gondola"],
    "horse": ["pony", "foal"], "cow": ["bull", "calf"], "sheep": ["lamb", "ram (animal)", "black sheep"],
    "knife": ["steak knife", "pocketknife"], "spoon": ["soupspoon", "wooden spoon"],
    "bottle": ["beer bottle", "wine bottle", "water bottle", "plastic bottle"], "handbag": ["clutch bag", "shoulder bag"],
    "cake": ["birthday cake", "wedding cake", "chocolate cake"], "tv": ["computer monitor"],
    "potted plant": ["flowerpot"], "wine glass": ["drinking glass"],
}


def _key(name: str) -> str:
    return re.sub(r"\s+", " ", name.strip().lower())


def lvis_readable(cat: dict) -> str:
    name = cat["name"]
    if name in LVIS_READABLE:
        return LVIS_READABLE[name]
    if "(" in name:
        raise SystemExit(f"LVIS name with parentheses has no readable form: {name}")
    return name.replace("_", " ")


def vocab() -> None:
    lvis = json.loads(LVIS_JSON.read_text())
    blinder = json.loads(VOCAB_SRC.read_text())["items"]
    coco = json.loads((DATA / "instances_val2017.json").read_text())["categories"]
    entries: dict[str, dict] = {}

    def add(name: str, source: str, **extra) -> None:  # type: ignore[no-untyped-def]
        k = _key(name)
        e = entries.setdefault(k, {"name": name, "sources": []})
        if source not in e["sources"]:
            e["sources"].append(source)
        for field, value in extra.items():
            e.setdefault(field, value)

    for item in blinder:
        add(item["en"], "blinder", vocab_id=item["id"], **({"coco": item["coco"]} if item.get("coco") else {}))
    for name in EXTRAS:
        add(name, "extra")
    for cat in coco:
        add(cat["name"], "coco", coco=cat["name"])
    for cat in sorted(lvis["categories"], key=lambda c: c["id"]):
        add(lvis_readable(cat), "lvis", lvis_id=cat["id"], lvis_name=cat["name"], lvis_frequency=cat["frequency"])
    for name in FILLERS:
        if len(entries) % 80 == 0:
            break
        if _key(name) not in entries:
            add(name, "filler")
    if len(entries) % 80:
        print(f"WARNING: {len(entries)} names is not a multiple of 80; Ultralytics will pad with dummy labels")

    by_en = {_key(i["en"]): i["id"] for i in blinder}
    by_coco = {_key(i["coco"]): i["id"] for i in blinder if i.get("coco")}
    for k, e in entries.items():
        if "vocab_id" not in e:
            vid = by_en.get(k) or by_coco.get(k) or SAME_AS_ID.get(e["name"]) or SAME_AS_ID.get(k)
            if vid:
                e["vocab_id"] = vid
        if "coco" not in e:
            cn = COCO_SAME.get(e["name"]) or COCO_SAME.get(k)
            if cn:
                e["coco"] = cn
    names = [e["name"] for e in entries.values()]
    out = {
        "about": "YOLOE-Blinder's fixed class list, in model order (index = class index of the Core ML model). "
                 "Built by yoloe_blinder.py vocab from shared/vocabulary.json (en), the explicit everyday / "
                 "navigation extras, COCO's 80 names, the 1,203 LVIS v1 categories (made readable) and everyday "
                 "fillers up to a multiple of 80; deduplicated case-insensitively (first spelling wins). "
                 "vocab_id = the shared/vocabulary.json id when it is the same thing; coco = the COCO class it "
                 "is; lvis_id = the LVIS v1 category it came from.",
        "count": len(names),
        "counts_by_source": {s: sum(1 for e in entries.values() if s in e["sources"])
                             for s in ("blinder", "extra", "coco", "lvis", "filler")},
        "with_vocab_id": sum(1 for e in entries.values() if e.get("vocab_id")),
        "names": list(entries.values()),
    }
    BIG_VOCAB.write_text(json.dumps(out, indent=1, ensure_ascii=False) + "\n")
    print(f"{len(names)} names -> {BIG_VOCAB.name}", out["counts_by_source"], "vocab ids:", out["with_vocab_id"])


def load_vocab() -> list[dict]:
    return json.loads(BIG_VOCAB.read_text())["names"]


# --------------------------------------------------------------------------- export
def detect_only(model) -> None:  # type: ignore[no-untyped-def]
    """Turn a YOLOE *segmentation* model into a YOLOE detection model in place (drops the mask branch)."""
    from ultralytics.nn.modules.head import YOLOEDetect, YOLOESegment
    from ultralytics.nn.tasks import YOLOEModel

    inner = model.model
    head = inner.model[-1]
    assert type(head) is YOLOESegment, type(head)
    head.__class__ = YOLOEDetect
    del head.proto, head.cv5
    inner.__class__ = YOLOEModel
    inner.task = model.task = "detect"


def build(size: str, names: list[str], text_pe=None):  # type: ignore[no-untyped-def]
    from ultralytics import YOLOE

    model = YOLOE(str(PT_DIR / f"yoloe-11{size}-seg.pt"))
    if text_pe is None:
        text_pe = model.get_text_pe(names)
    model.set_classes(names, text_pe)
    detect_only(model)
    return model, text_pe


def export(sizes: str, precisions: str, agnostic: bool) -> None:
    import os

    import torch

    names = [e["name"] for e in load_vocab()]
    CANDIDATES.mkdir(parents=True, exist_ok=True)
    CLIP_DIR.mkdir(parents=True, exist_ok=True)
    os.chdir(CLIP_DIR)  # Ultralytics finds / downloads mobileclip_blt.ts in the working directory
    for size in sizes:
        # the embeddings go through the model's own text head (reprta), so they are per model size
        pe_cache = CLIP_DIR / f"text_pe_yoloe-11{size}_{len(names)}.pt"
        text_pe = torch.load(pe_cache) if pe_cache.exists() else None
        for precision in precisions.split(","):
            tag = f"yoloe-11{size}-{precision}" + ("-agnostic" if agnostic else "")
            target = CANDIDATES / f"{tag}.mlpackage"
            if target.exists():
                print("exists", target.name)
                continue
            model, text_pe = build(size, names, text_pe)
            if not pe_cache.exists():
                torch.save(text_pe, pe_cache)
            flags = {"half": True} if precision == "fp16" else {"int8": True}
            t0 = time.time()
            made = Path(model.export(format="coreml", nms=True, imgsz=640, agnostic_nms=agnostic, **flags))
            shutil.move(str(made), target)
            print("exported", target.name, f"{c11.size_mb(target):.1f} MB in {time.time() - t0:.0f} s", flush=True)


# --------------------------------------------------------------------------- bench
def predict_all(model, info: dict, images: list[tuple[int, Path]], conf: float, timed: bool):  # type: ignore[no-untyped-def]
    """[(image_id, label_index, [x, y, w, h] in pixels, score)], ms per image (after 10 warm-up)."""
    import numpy as np
    from PIL import Image

    w_in, h_in = info["image_input"]["width"], info["image_input"]["height"]
    dets, times = [], []
    for k, (image_id, path) in enumerate(images):
        photo = Image.open(path).convert("RGB")
        W, H = photo.size
        feed = {info["image_input"]["name"]: photo.resize((w_in, h_in), Image.BILINEAR),
                "iouThreshold": IOU, "confidenceThreshold": conf}
        t0 = time.perf_counter()
        out = model.predict(feed)
        if timed and k >= 10:
            times.append((time.perf_counter() - t0) * 1000)
        scores, coords = np.asarray(out["confidence"]), np.asarray(out["coordinates"])
        for row, (cx, cy, w, h) in zip(scores, coords, strict=True):
            j = int(np.argmax(row))
            if float(row[j]) >= conf:
                dets.append((image_id, j, [float((cx - w / 2) * W), float((cy - h / 2) * H), float(w * W),
                                           float(h * H)], float(row[j])))
    return dets, times


def coco_maps(vocab_entries: list[dict], coco_id: dict[str, int]) -> tuple[dict[int, int], dict[int, int]]:
    strict, loose = {}, {}
    kind_of = {_key(n): c for c, ns in COCO_KIND_OF.items() for n in ns}
    for j, e in enumerate(vocab_entries):
        if e.get("coco"):
            strict[j] = loose[j] = coco_id[e["coco"]]
        elif _key(e["name"]) in kind_of:
            loose[j] = coco_id[kind_of[_key(e["name"])]]
    return strict, loose


def lvis_map(vocab_entries: list[dict], lvis_cats: list[dict]) -> dict[int, int]:
    """YOLOE class index -> LVIS category id: its own LVIS origin, or the same COCO class's LVIS category."""
    by_readable = {_key(lvis_readable(c)): c["id"] for c in lvis_cats}
    out = {}
    for j, e in enumerate(vocab_entries):
        if e.get("lvis_id"):
            out[j] = e["lvis_id"]
        elif e.get("coco") and _key(e["coco"]) in by_readable:
            out[j] = by_readable[_key(e["coco"])]
        elif e.get("coco"):
            readable = {"tv": "television", "mouse": "computer mouse", "couch": "sofa", "tie": "necktie",
                        "skis": "ski", "wine glass": "wineglass", "donut": "doughnut", "hair drier": "hair dryer",
                        "keyboard": "computer keyboard", "remote": "remote control"}.get(e["coco"])
            if readable and _key(readable) in by_readable:
                out[j] = by_readable[_key(readable)]
    return out


def lvis_eval(lvis_gt_path: Path, image_ids: list[int], dets: list[dict]) -> dict:
    import types

    for stub in ("cv2", "matplotlib", "matplotlib.pyplot", "matplotlib.patches"):  # only lvis.vis needs them
        sys.modules.setdefault(stub, types.ModuleType(stub))
    sys.modules["matplotlib.patches"].Polygon = object  # type: ignore[attr-defined]
    import numpy as np

    if not hasattr(np, "float"):  # lvis 0.5.3 still uses the alias NumPy 1.24 removed
        np.float = float  # type: ignore[attr-defined]
    from lvis import LVIS, LVISEval, LVISResults

    with contextlib.redirect_stdout(io.StringIO()):
        gt = LVIS(str(lvis_gt_path))
        res = LVISResults(gt, dets, max_dets=300)
        ev = LVISEval(gt, res, "bbox")
        ev.params.img_ids = image_ids
        ev.run()
    r = {k: round(float(v), 4) for k, v in ev.results.items()}
    return {"AP": r["AP"], "AP50": r["AP50"], "AP75": r["AP75"], "APr": r["APr"], "APc": r["APc"], "APf": r["APf"]}


def bench(pick: str | None) -> None:
    import coremltools as ct
    from pycocotools.coco import COCO

    entries = load_vocab()
    with contextlib.redirect_stdout(io.StringIO()):
        coco = COCO(str(c11.ANNOTATIONS))
    holdout = c11.image_sets(coco.dataset)["holdout"]
    ids = [i["id"] for i in holdout]
    images = [(i["id"], c11.IMAGES / i["file_name"]) for i in holdout]
    c11.selftest(coco, holdout)
    coco_id = {c["name"]: c["id"] for c in coco.dataset["categories"]}
    strict, loose = coco_maps(entries, coco_id)

    lvis = json.loads(LVIS_JSON.read_text())
    lvis_img = {i["id"] for i in lvis["images"]}
    lvis_ids = [i for i in ids if i in lvis_img]
    to_lvis = lvis_map(entries, lvis["categories"])
    lvis_sub = DATA / "lvis_v1_val_holdout.json"  # the LVIS ground truth cut down to the shared images (faster)
    if not lvis_sub.exists():
        keep = set(lvis_ids)
        lvis_sub.write_text(json.dumps({**lvis, "images": [i for i in lvis["images"] if i["id"] in keep],
                                        "annotations": [a for a in lvis["annotations"] if a["image_id"] in keep]}))
    del lvis
    gt_sub = json.loads(lvis_sub.read_text())["annotations"]  # selftest: LVIS ground truth as detections -> AP 1
    lv_self = lvis_eval(lvis_sub, lvis_ids, [{"image_id": a["image_id"], "category_id": a["category_id"],
                                              "bbox": a["bbox"], "score": 1.0} for a in gt_sub])
    assert lv_self["AP"] > 0.99 and lv_self["AP50"] > 0.99, lv_self
    print("lvis selftest ok", lv_self, f"{len(gt_sub)} objects on {len(lvis_ids)} images")

    previous = json.loads(RESULTS_OUT.read_text()) if RESULTS_OUT.exists() else {"results": []}
    done = {r["model"]: r for r in previous["results"]}
    results = []
    for path in sorted(CANDIDATES.glob("*.mlpackage")):
        if path.stem in done:
            results.append(done[path.stem])
            continue
        model = ct.models.MLModel(str(path), compute_units=ct.ComputeUnit.ALL)
        info = c11.describe(model)
        assert len(info["labels"]) == len(entries), (len(info["labels"]), len(entries))
        low, _ = predict_all(model, info, images, LOW_CONF, timed=False)
        _, times = predict_all(model, info, images, PHONE_CONF, timed=True)
        row = {"model": path.stem, "file": str(path.relative_to(HERE)), "size_mb": round(c11.size_mb(path), 1),
               "ms_per_image": round(sum(times) / len(times), 2),
               "metadata": {k: v for k, v in info.items() if k != "labels"} | {"n_labels": len(info["labels"])}}
        for map_name, mapping in (("coco80_strict", strict), ("coco80_with_subkinds", loose)):
            def to_coco(conf: float, mapping=mapping) -> list[dict]:  # type: ignore[no-untyped-def]
                return [{"image_id": i, "category_id": mapping[j], "bbox": b, "score": s}
                        for i, j, b, s in low if j in mapping and s >= conf]
            row[map_name] = {"standard_conf_0.001": c11.evaluate(coco, ids, to_coco(LOW_CONF)),
                             "phone_conf_0.4": c11.evaluate(coco, ids, to_coco(PHONE_CONF))}
        lv = [{"image_id": i, "category_id": to_lvis[j], "bbox": b, "score": s}
              for i, j, b, s in low if j in to_lvis and i in set(lvis_ids)]
        row["lvis"] = {"standard_conf_0.001": lvis_eval(lvis_sub, lvis_ids, lv),
                       "phone_conf_0.4": lvis_eval(lvis_sub, lvis_ids, [d for d in lv if d["score"] >= PHONE_CONF])}
        phone = [d for d in low if d[3] >= PHONE_CONF]
        row["phone_conf_0.4_detections"] = {"total": len(phone),
                                            "outside_coco80": sum(1 for d in phone if d[1] not in strict),
                                            "per_image": round(len(phone) / len(images), 2)}
        results.append(row)
        s, p = row["coco80_strict"]["standard_conf_0.001"], row["coco80_strict"]["phone_conf_0.4"]
        lvs = row["lvis"]["standard_conf_0.001"]
        print(f'{path.stem:28s} {row["size_mb"]:6.1f} MB {row["ms_per_image"]:6.2f} ms | COCO mAP50 {s["map50"]:.3f} '
              f'mAP50-95 {s["map50_95"]:.3f} @0.4: {p["map50"]:.3f}/{p["map50_95"]:.3f} P {p["precision"]:.3f} '
              f'R {p["recall"]:.3f} | LVIS AP {lvs["AP"]:.3f} AP50 {lvs["AP50"]:.3f} APr {lvs["APr"]:.3f}', flush=True)
        _write_results(results, ids, lvis_ids, pick=None)

    _write_results(results, ids, lvis_ids, pick)
    if pick:
        src = CANDIDATES / f"{pick}.mlpackage"
        if CHOSEN.exists():
            shutil.rmtree(CHOSEN)
        shutil.copytree(src, CHOSEN)
        write_labels(entries)
        print("copied", src.name, "->", CHOSEN, f"{c11.size_mb(CHOSEN):.1f} MB")


def _write_results(results: list[dict], ids: list[int], lvis_ids: list[int], pick: str | None) -> None:
    ref = json.loads((EXPORT / "yolo11_vs_yolov3.json").read_text())
    yolo11 = next(r for r in ref["results"] if r["model"] == "yolo11m-int8")
    previous = json.loads(RESULTS_OUT.read_text()) if RESULTS_OUT.exists() else {}
    report = {
        "setup": {
            "images": f"{len(ids)} COCO val2017 images of compare_yolo11.py's holdout set (data/val2017); "
                      f"LVIS scores on the {len(lvis_ids)} of them that are also LVIS v1 val images",
            "preprocessing": "stretched to 640x640 (Vision .scaleFill)", "iou_threshold": IOU,
            "phone_confidence": PHONE_CONF, "standard_confidence": LOW_CONF,
            "compute_units": "ALL (Neural Engine allowed)",
            "coco80_strict": "only YOLOE names that are a COCO class (COCO's own names, Blinder names with that "
                             "COCO label, LVIS synonyms like 'television' -> tv); every other detection dropped",
            "coco80_with_subkinds": "strict + obvious sub-kinds (yoloe_blinder.COCO_KIND_OF, e.g. armchair -> "
                                    "chair, puppy -> dog, minivan -> car)",
            "lvis": "lvis package LVISEval (federated: neg_category_ids / not_exhaustive_category_ids respected, "
                    "max 300 detections per image), one label per box (the arg-max, as the phone reads it); "
                    "YOLOE names map to their LVIS origin, COCO/Blinder names to the same LVIS category",
            "timing": "mean MLModel.predict ms per image at confidence 0.4 over the images after 10 warm-up, this Mac",
            "yolo11m_reference": "from export/yolo11_vs_yolov3.json (same images, same harness)",
        },
        "yolo11m_int8_reference": {"size_mb": yolo11["size_mb"], "ms_per_image": yolo11["ms_per_image"],
                                   "coco80": yolo11["holdout"]},
        "results": results,
        "chosen": pick or previous.get("chosen"),
    }
    RESULTS_OUT.write_text(json.dumps(report, indent=1) + "\n")


def write_labels(entries: list[dict]) -> None:
    out = {
        "about": "Class labels of export/YOLOE-Blinder.mlpackage in model order (Vision's "
                 "VNRecognizedObjectObservation.labels[0].identifier is `name`). vocab_id = the "
                 "shared/vocabulary.json id when the label is the same thing, else null. Full provenance: "
                 "big_vocabulary.json.",
        "count": len(entries),
        "labels": [e["name"] for e in entries],
        "vocab_id": {e["name"]: e["vocab_id"] for e in entries if e.get("vocab_id")},
    }
    LABELS_OUT.write_text(json.dumps(out, indent=1, ensure_ascii=False) + "\n")


# --------------------------------------------------------------------------- look
def look(model_path: Path, n: int = 20, conf: float = 0.25, top: int = 8) -> None:
    import coremltools as ct
    from PIL import Image, ImageDraw

    model = ct.models.MLModel(str(model_path), compute_units=ct.ComputeUnit.ALL)
    info = c11.describe(model)
    labels = info["labels"]
    photos = sorted(LOOK_IMAGES.glob("*.jpg"))
    step = max(1, len(photos) // n)
    photos = photos[::step][:n]
    sheet_dir = HERE / "weights" / "yoloe" / "qualitative"
    sheet_dir.mkdir(parents=True, exist_ok=True)
    lines = [f"# YOLOE-Blinder: top detections on {len(photos)} photos",
             "",
             f"Model `{model_path.name}`, {len(labels)} labels. Photos: every {step}th of "
             f"`models/door-yolo/data/images/val` (held-out door photos), stretched to 640x640 like the phone. "
             f"Up to {top} detections per photo with confidence >= {conf}; **bold** = at or above the phone's "
             f"0.4. Box = [x, y, w, h] as fractions of the photo. Annotated copies (gitignored): "
             f"`models/apple-detection/weights/yoloe/qualitative/`.", ""]
    for k, path in enumerate(photos):
        dets, _ = predict_all(model, info, [(k, path)], conf, timed=False)
        photo = Image.open(path).convert("RGB")
        W, H = photo.size
        dets = sorted(dets, key=lambda d: -d[3])[:top]
        lines.append(f"## {k + 1}. `{path.name}` ({W}x{H})")
        if not dets:
            lines.append("- (nothing at >= %.2f)" % conf)
        draw = ImageDraw.Draw(photo)
        for _, j, (x, y, w, h), s in dets:
            mark = "**" if s >= PHONE_CONF else ""
            lines.append(f"- {mark}{labels[j]} {s:.2f}{mark}  [{x / W:.2f}, {y / H:.2f}, {w / W:.2f}, {h / H:.2f}]")
            color = (255, 59, 48) if s >= PHONE_CONF else (255, 204, 0)
            draw.rectangle([x, y, x + w, y + h], outline=color, width=max(2, W // 300))
            draw.text((x + 4, y + 4), f"{labels[j]} {s:.2f}", fill=color)
        photo.save(sheet_dir / path.name, quality=85)
        lines.append("")
    LOOK_OUT.write_text("\n".join(lines))
    print("wrote", LOOK_OUT)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("step", choices=["vocab", "export", "bench", "look"])
    ap.add_argument("--sizes", default="sm")
    ap.add_argument("--precisions", default="fp16,int8")
    ap.add_argument("--agnostic", action="store_true", help="export: class-agnostic NMS (one label per object)")
    ap.add_argument("--pick", help="bench: copy weights/yoloe/<PICK>.mlpackage to export/YOLOE-Blinder.mlpackage")
    ap.add_argument("--model", default=str(CHOSEN), help="look: the .mlpackage to show")
    args = ap.parse_args()
    if args.step == "vocab":
        vocab()
    elif args.step == "export":
        export(args.sizes, args.precisions, args.agnostic)
    elif args.step == "bench":
        bench(args.pick)
    else:
        look(Path(args.model))


if __name__ == "__main__":
    main()
