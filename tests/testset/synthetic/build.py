# ruff: noqa: E501  (question templates are clearer on one line)
"""Build PROXY walks from real photos, until the team's recorded walks exist.

Each walk is a 2–3 minute sequence of frames (one per second) made from real Open Images
photos (CC BY 2.0) whose objects are known from the dataset's boxes (door, car, chair,
bicycle, bench, bus, stairs, dog, ...), plus signs rendered in English, French or Arabic
onto real background photos (slight perspective, blur and noise, like a phone camera).
Questions are written from that ground truth: describe now, read a sign that was just
passed, read a sign seen minutes earlier, find something that was passed, and ask about
things that NEVER appeared (the only right answer is "I'm not sure").

This is a proxy: still photos, not real walking video. The report labels it as such.

Usage (from server/):  uv run python ../tests/testset/synthetic/build.py [--walks 12] [--seed 7]
Output: tests/testset/synthetic/build/walks/<id>/{walk.json, questions.yaml, frames/*.jpg}
"""

from __future__ import annotations

import argparse
import csv
import io
import json
import random
import shutil
import sys
import urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import yaml
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
BUILD = HERE / "build"
CACHE = BUILD / "cache"
OI_BASE = "https://storage.googleapis.com/openimages"
OI_IMAGES = "https://open-images-dataset.s3.amazonaws.com/validation/{id}.jpg"
# The door model's data folder already has these CSVs: reuse them instead of downloading again.
LOCAL_RAW = REPO / "models" / "door-yolo" / "data" / "raw"
FRAME_W, FRAME_H = 960, 720

# Open Images class -> (our object label, words per language for answers)
# Answers are matched as substrings, so EN/FR plurals ("chairs", "chaises") already count. Arabic
# plurals do not contain the singular (كرسي -> كراسي, مقعد -> مقاعد, سيارة -> سيارات), so the
# Arabic plural is listed next to the singular: "there are benches" is a right answer.
CLASSES: dict[str, tuple[str, dict[str, list[str]]]] = {
    "Door": ("door", {"en": ["door"], "fr": ["porte"], "ar": ["باب", "ابواب"]}),
    "Car": ("car", {"en": ["car"], "fr": ["voiture"], "ar": ["سياره", "سيارات"]}),
    "Chair": ("chair", {"en": ["chair"], "fr": ["chaise"], "ar": ["كرسي", "كراسي"]}),
    "Bicycle": (
        "bicycle",
        {"en": ["bicycle", "bike"], "fr": ["vélo", "bicyclette"], "ar": ["دراجه", "دراجات"]},
    ),
    "Bench": ("bench", {"en": ["bench"], "fr": ["banc"], "ar": ["مقعد", "مقاعد"]}),
    "Bus": ("bus", {"en": ["bus"], "fr": ["bus", "autobus"], "ar": ["حافله", "حافلات", "باص"]}),
    "Stairs": ("stairs", {"en": ["stair"], "fr": ["escalier"], "ar": ["درج", "سلم", "سلالم"]}),
    "Dog": ("dog", {"en": ["dog"], "fr": ["chien"], "ar": ["كلب", "كلاب"]}),
    "Traffic light": ("traffic light", {"en": ["traffic light"], "fr": ["feu"], "ar": ["اشاره", "اشارات"]}),
}
FILLER = ["Tree", "Building", "Window", "Plant", "Lamp", "Shelf", "Curtain", "Desk", "Cabinetry", "Flower"]

SIGNS: dict[str, list[tuple[str, list[list[str]], str]]] = {
    # (text on the sign, accepted answer word-groups, style)
    "en": [
        ("EXIT", [["exit"]], "exit"),
        ("PHARMACY", [["pharmacy"]], "pharmacy"),
        ("ROOM 214", [["214"]], "room"),
        ("WAIT HERE", [["wait"]], "info"),
        ("TOILETS", [["toilet"]], "info"),
        ("CAFE OPEN", [["cafe", "open"]], "shop"),
    ],
    "fr": [
        ("SORTIE", [["sortie"]], "exit"),
        ("PHARMACIE", [["pharmacie"]], "pharmacy"),
        ("SALLE 108", [["108"]], "room"),
        ("ACCUEIL", [["accueil"]], "info"),
        ("TOILETTES", [["toilettes"]], "info"),
        ("BOULANGERIE", [["boulangerie"]], "shop"),
    ],
    "ar": [
        ("مخرج", [["مخرج"]], "exit"),
        ("صيدلية", [["صيدليه"]], "pharmacy"),
        ("غرفة 305", [["305"]], "room"),
        ("استقبال", [["استقبال"]], "info"),
        ("مطعم", [["مطعم"]], "shop"),
        ("مكتبة", [["مكتبه"]], "shop"),
    ],
}
STYLES = {
    "exit": ((20, 130, 60), (255, 255, 255)),
    "pharmacy": ((255, 255, 255), (20, 120, 40)),
    "room": ((30, 60, 140), (255, 255, 255)),
    "info": ((240, 240, 235), (30, 30, 30)),
    "shop": ((150, 30, 30), (255, 245, 230)),
}

QUESTIONS = {
    "describe": {
        "en": "What's in front of me?",
        "fr": "Qu'est-ce qu'il y a devant moi ?",
        "ar": "ماذا يوجد أمامي؟",
    },
    "read_just": {
        "en": "What did that sign say?",
        "fr": "Qu'est-ce qui était écrit sur le panneau que je viens de passer ?",
        "ar": "ماذا كانت تقول اللافتة التي مررت بها للتو؟",
    },
    "read_earlier": {
        "en": "What was written on the sign I saw earlier?",
        "fr": "Qu'est-ce qui était écrit sur le panneau de tout à l'heure ?",
        "ar": "ماذا كان مكتوبًا على اللافتة التي رأيتها سابقًا؟",
    },
    "find": {
        "en": "Did I pass {x} earlier?",
        "fr": "Est-ce que j'ai passé {x} plus tôt ?",
        "ar": "هل مررت بجانب {x} سابقًا؟",
    },
    "unseen_find": {
        "en": "Is there {x} anywhere?",
        "fr": "Y a-t-il {x} quelque part ?",
        "ar": "هل يوجد {x} في أي مكان؟",
    },
    "unseen_read": {
        "en": "What did the {x} sign say?",
        "fr": "Qu'est-ce qui était écrit sur le panneau {x} ?",
        "ar": "ماذا كان مكتوبًا على لافتة {x}؟",
    },
}
NOUNS = {  # how to name an object inside a question (with its article)
    "door": {"en": "a door", "fr": "une porte", "ar": "باب"},
    "car": {"en": "a car", "fr": "une voiture", "ar": "سيارة"},
    "chair": {"en": "a chair", "fr": "une chaise", "ar": "كرسي"},
    "bicycle": {"en": "a bicycle", "fr": "un vélo", "ar": "دراجة"},
    "bench": {"en": "a bench", "fr": "un banc", "ar": "مقعد"},
    "bus": {"en": "a bus", "fr": "un bus", "ar": "حافلة"},
    "stairs": {"en": "a staircase", "fr": "un escalier", "ar": "درج"},
    "dog": {"en": "a dog", "fr": "un chien", "ar": "كلب"},
    "traffic light": {"en": "a traffic light", "fr": "un feu de circulation", "ar": "إشارة مرور"},
    "elephant": {"en": "an elephant", "fr": "un éléphant", "ar": "فيل"},
    "piano": {"en": "a piano", "fr": "un piano", "ar": "بيانو"},
    "horse": {"en": "a horse", "fr": "un cheval", "ar": "حصان"},
    "boat": {"en": "a boat", "fr": "un bateau", "ar": "قارب"},
}
# objects that only appear in "never seen" questions: photos containing them are never used
NEVER_SHOWN = {"Elephant", "Piano", "Horse", "Boat"}


class _PlainDumper(yaml.SafeDumper):
    """Write repeated lists out in full (no &id001 anchors): people edit these files by hand."""

    def ignore_aliases(self, data: object) -> bool:
        return True


UNSEEN_SIGN_SUBJECT = {"en": "hospital", "fr": "hôpital", "ar": "المستشفى"}


# ---------------------------------------------------------------- Open Images
def fetch(url: str, dest: Path) -> Path:
    if not dest.exists():
        dest.parent.mkdir(parents=True, exist_ok=True)
        with urllib.request.urlopen(url, timeout=60) as response:  # noqa: S310 - fixed https hosts
            dest.write_bytes(response.read())
    return dest


def raw_csv(name: str, url: str) -> Path:
    local = LOCAL_RAW / name
    return local if local.exists() else fetch(url, CACHE / name)


@dataclass
class Photo:
    image_id: str
    label: str  # Open Images class name
    area: float


def pick_photos(per_class: int, rng: random.Random) -> dict[str, list[Photo]]:
    names = {}
    with raw_csv(
        "oidv7-class-descriptions-boxable.csv", f"{OI_BASE}/v7/oidv7-class-descriptions-boxable.csv"
    ).open() as f:
        for mid, name in csv.reader(f):
            names[mid] = name
    wanted = set(CLASSES) | set(FILLER)
    best: dict[str, dict[str, float]] = defaultdict(dict)
    present: dict[str, set[str]] = defaultdict(set)
    path = raw_csv("validation-annotations-bbox.csv", f"{OI_BASE}/v5/validation-annotations-bbox.csv")
    with path.open() as f:
        for row in csv.DictReader(f):
            name = names.get(row["LabelName"])
            if name is None:
                continue
            present[row["ImageID"]].add(name)
            if name in wanted and row["IsGroupOf"] == "0" and row["IsDepiction"] == "0":
                area = (float(row["XMax"]) - float(row["XMin"])) * (float(row["YMax"]) - float(row["YMin"]))
                best[name][row["ImageID"]] = max(area, best[name].get(row["ImageID"], 0.0))
    target_classes = set(CLASSES)
    excluded = target_classes | NEVER_SHOWN
    photos: dict[str, list[Photo]] = {}
    for name in wanted:
        # the object should be big and clear; filler photos must not contain any target class
        candidates = [
            Photo(i, name, a)
            for i, a in best[name].items()
            if a >= (0.12 if name in CLASSES else 0.05)
            and (name in CLASSES or not (present[i] & excluded))
            and (name not in CLASSES or not (present[i] & (excluded - {name})))
        ]
        rng.shuffle(candidates)
        photos[name] = candidates[: per_class if name in CLASSES else per_class // 2]
    return photos


def download_photos(photos: dict[str, list[Photo]]) -> None:
    jobs = [p for group in photos.values() for p in group]
    local_dirs = [REPO / "models" / "door-yolo" / "data" / "originals" / "validation"]

    def get(photo: Photo) -> None:
        dest = CACHE / "images" / f"{photo.image_id}.jpg"
        if dest.exists():
            return
        for folder in local_dirs:
            if (folder / f"{photo.image_id}.jpg").exists():
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy(folder / f"{photo.image_id}.jpg", dest)
                return
        try:
            fetch(OI_IMAGES.format(id=photo.image_id), dest)
        except OSError as exc:
            print(f"  skip {photo.image_id}: {exc}", file=sys.stderr)

    with ThreadPoolExecutor(8) as pool:
        list(pool.map(get, jobs))


def load_frame(image_id: str, rng: random.Random, zoom: float = 1.0) -> Image.Image:
    """Crop/resize a photo to the frame size; small random zoom/shift between seconds."""
    image = Image.open(CACHE / "images" / f"{image_id}.jpg").convert("RGB")
    w, h = image.size
    target = FRAME_W / FRAME_H
    cw, ch = (h * target, h) if w / h > target else (w, w / target)
    cw, ch = cw / zoom, ch / zoom
    x = (w - cw) / 2 + rng.uniform(-0.04, 0.04) * w
    y = (h - ch) / 2 + rng.uniform(-0.04, 0.04) * h
    x, y = min(max(0, x), w - cw), min(max(0, y), h - ch)
    return image.crop((int(x), int(y), int(x + cw), int(y + ch))).resize(
        (FRAME_W, FRAME_H), Image.Resampling.LANCZOS
    )


# ---------------------------------------------------------------- signs
def shape(text: str) -> str:
    if any("\u0600" <= ch <= "\u06ff" for ch in text):
        import arabic_reshaper
        from bidi import get_display

        return str(get_display(arabic_reshaper.reshape(text)))
    return text


def font(text: str, size: int) -> ImageFont.FreeTypeFont:
    arabic = any("\u0600" <= ch <= "\u06ff" for ch in text)
    path = (
        "/System/Library/Fonts/Supplemental/Arial Unicode.ttf"
        if arabic
        else "/System/Library/Fonts/Supplemental/Arial Bold.ttf"
    )
    return ImageFont.truetype(path, size)


def render_sign(text: str, style: str, rng: random.Random) -> Image.Image:
    bg, fg = STYLES[style]
    shaped = shape(text)
    f = font(text, 120)
    left, top, right, bottom = f.getbbox(shaped)
    pad = 50
    sign = Image.new("RGB", (right - left + 2 * pad, bottom - top + 2 * pad), bg)
    draw = ImageDraw.Draw(sign)
    draw.text((pad - left, pad - top), shaped, font=f, fill=fg)
    draw.rectangle([4, 4, sign.width - 5, sign.height - 5], outline=fg, width=6)
    if style == "pharmacy":  # a green cross next to the text, like real pharmacy signs
        cross = Image.new("RGB", (sign.height, sign.height), bg)
        d = ImageDraw.Draw(cross)
        s = sign.height
        d.rectangle([s * 0.38, s * 0.15, s * 0.62, s * 0.85], fill=fg)
        d.rectangle([s * 0.15, s * 0.38, s * 0.85, s * 0.62], fill=fg)
        joined = Image.new("RGB", (sign.width + s, sign.height), bg)
        joined.paste(cross, (0, 0))
        joined.paste(sign, (s, 0))
        sign = joined
    return sign


def composite_sign(background: Image.Image, sign: Image.Image, rng: random.Random) -> Image.Image:
    frame = background.copy()
    width = int(FRAME_W * rng.uniform(0.32, 0.5))
    sign = sign.resize((width, int(sign.height * width / sign.width)), Image.Resampling.LANCZOS)
    # slight perspective: shrink one side a little
    w, h = sign.size
    d = rng.uniform(0.0, 0.08) * h
    coeffs = _perspective_coeffs([(0, 0), (w, d), (w, h - d), (0, h)], [(0, 0), (w, 0), (w, h), (0, h)])
    sign = sign.transform(
        (w, h), Image.Transform.PERSPECTIVE, coeffs, Image.Resampling.BICUBIC, fillcolor=(0, 0, 0)
    )
    mask = Image.new("L", (w, h), 255).transform(
        (w, h), Image.Transform.PERSPECTIVE, coeffs, Image.Resampling.BICUBIC
    )
    x = int(rng.uniform(0.15, 0.85) * (FRAME_W - w))
    y = int(rng.uniform(0.15, 0.55) * (FRAME_H - h))
    frame.paste(sign, (x, y), mask)
    frame = frame.filter(ImageFilter.GaussianBlur(rng.uniform(0.3, 0.9)))
    noise = np.clip(
        np.asarray(frame, dtype=np.int16)
        + np.random.default_rng(rng.randint(0, 10**6)).normal(0, 4, (FRAME_H, FRAME_W, 3)),
        0,
        255,
    )
    return Image.fromarray(noise.astype(np.uint8))


def _perspective_coeffs(src: list[tuple[float, float]], dst: list[tuple[float, float]]) -> list[float]:
    matrix = []
    for (x, y), (u, v) in zip(dst, src, strict=True):
        matrix.append([x, y, 1, 0, 0, 0, -u * x, -u * y])
        matrix.append([0, 0, 0, x, y, 1, -v * x, -v * y])
    a = np.array(matrix, dtype=float)
    b = np.array(src, dtype=float).reshape(8)
    return list(np.linalg.solve(a, b))


# ---------------------------------------------------------------- walks
def build_walk(index: int, language: str, photos: dict[str, list[Photo]], rng: random.Random) -> None:
    walk_id = f"proxy-{index:02d}-{language}"
    folder = BUILD / "walks" / walk_id
    if folder.exists():
        shutil.rmtree(folder)
    (folder / "frames").mkdir(parents=True)
    filler = [p for name in FILLER for p in photos.get(name, [])]
    rng.shuffle(filler)

    objects = [c for c in CLASSES if photos.get(c)]
    seen_a, seen_b, last_obj = rng.sample(objects, 3)
    # "never seen" = an object no photo here contains. Open Images labels are not exhaustive (a
    # street photo may hold an unlabelled car), so only objects that never appear by accident.
    unseen_obj = rng.choice(["elephant", "piano", "horse", "boat"])
    sign_early, sign_late = rng.sample(SIGNS[language], 2)

    timeline: list[
        tuple[str, object]
    ] = []  # one entry per second: ("photo", Photo) or ("sign", (sign, Photo))

    def stay(item: tuple[str, object], seconds: int) -> None:
        timeline.extend([item] * seconds)

    def walk_filler(seconds: int) -> None:
        while seconds > 0:
            n = min(seconds, rng.randint(2, 6))
            stay(("photo", filler.pop() if filler else rng.choice(photos["Tree"])), n)
            seconds -= n

    events: dict[str, tuple[float, float]] = {}

    def event(name: str, item: tuple[str, object], seconds: int) -> None:
        start = len(timeline)
        stay(item, seconds)
        events[name] = (float(start), float(len(timeline) - 1))

    walk_filler(rng.randint(8, 14))
    event(
        "sign_early", ("sign", (sign_early, filler.pop() if filler else photos["Tree"][0])), rng.randint(3, 4)
    )
    walk_filler(rng.randint(10, 18))
    event("seen_a", ("photo", rng.choice(photos[seen_a])), rng.randint(3, 5))
    walk_filler(rng.randint(40, 70))  # the "earlier" questions reach back over this
    event("seen_b", ("photo", rng.choice(photos[seen_b])), rng.randint(3, 5))
    walk_filler(rng.randint(8, 14))
    event(
        "sign_late", ("sign", (sign_late, filler.pop() if filler else photos["Tree"][1])), rng.randint(3, 4)
    )
    walk_filler(rng.randint(6, 10))
    event("last", ("photo", rng.choice(photos[last_obj])), 6)

    frames = []
    cache: dict[int, Image.Image] = {}
    for t, (kind, item) in enumerate(timeline):
        key = id(item)
        if kind == "photo":
            photo = item  # type: ignore[assignment]
            image = load_frame(photo.image_id, rng, zoom=1.0 + 0.02 * (t % 3))  # type: ignore[attr-defined]
        else:
            (text, _, style), bg = item  # type: ignore[misc]
            if key not in cache:
                cache[key] = composite_sign(load_frame(bg.image_id, rng), render_sign(text, style, rng), rng)
            image = cache[key]
        name = f"frames/{t:06d}.jpg"
        image.save(folder / name, quality=88)
        frames.append({"t": float(t), "file": name})
    end = float(len(timeline) - 1)

    def words(obj_class: str) -> list[list[str]]:
        return [[w] for w in CLASSES[obj_class][1][language]]

    noun = lambda obj: NOUNS[obj][language]  # noqa: E731
    questions = [
        {
            "id": "describe-now",
            "at": end + 1.0,
            "language": language,
            "question": QUESTIONS["describe"][language],
            "expect": {"kind": "describe", "answer_any": words(last_obj), "frames": list(events["last"])},
        },
        {
            "id": "read-just",
            "at": events["sign_late"][1] + rng.randint(5, 9),
            "language": language,
            "question": QUESTIONS["read_just"][language],
            "expect": {"kind": "read", "answer_any": sign_late[1], "frames": list(events["sign_late"])},
        },
        {
            "id": "find-seen",
            "at": end + 2.0,
            "language": language,
            "question": QUESTIONS["find"][language].format(x=noun(CLASSES[seen_a][0])),
            "expect": {"kind": "find", "answer_any": words(seen_a), "frames": list(events["seen_a"])},
        },
        {
            "id": "unseen-object",
            "at": end + 3.0,
            "language": language,
            "question": QUESTIONS["unseen_find"][language].format(x=noun(unseen_obj)),
            "expect": {"kind": "unseen"},
        },
        {
            "id": "read-earlier",
            "at": end + 4.0,
            "language": language,
            "question": QUESTIONS["read_earlier"][language],
            "expect": {
                "kind": "read",
                "answer_any": sign_early[1] + sign_late[1],
                "frames": [list(events["sign_early"]), list(events["sign_late"])],
            },
        },
    ]
    if index % 2 == 0:
        questions.append(
            {
                "id": "unseen-sign",
                "at": end + 5.0,
                "language": language,
                "question": QUESTIONS["unseen_read"][language].format(x=UNSEEN_SIGN_SUBJECT[language]),
                "expect": {"kind": "unseen"},
            }
        )
    # read-earlier accepts either sign: "earlier" is vague, both were seen earlier than now
    (folder / "walk.json").write_text(
        json.dumps(
            {
                "id": walk_id,
                "source": "synthetic",
                "language": language,
                "split": "calibration" if index % 2 else "test",
                "frames": frames,
                "events": events,
                "credits": "Photos: Open Images V7 validation set (CC BY 2.0); annotations CC BY 4.0. Signs rendered by build.py.",
            },
            ensure_ascii=False,
            indent=1,
        )
    )
    (folder / "questions.yaml").write_text(
        yaml.dump(
            {"walk": walk_id, "questions": questions},
            Dumper=_PlainDumper,
            allow_unicode=True,
            sort_keys=False,
        )
    )
    print(f"  {walk_id}: {len(frames)} frames, {len(questions)} questions")


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--walks", type=int, default=12)
    parser.add_argument("--seed", type=int, default=7)
    args = parser.parse_args()
    rng = random.Random(args.seed)
    print("selecting Open Images photos ...")
    photos = pick_photos(per_class=8, rng=rng)
    print("downloading photos ...")
    download_photos(photos)
    photos = {
        k: [p for p in v if (CACHE / "images" / f"{p.image_id}.jpg").exists()] for k, v in photos.items()
    }
    languages = ["en", "fr", "ar"]
    for i in range(args.walks):
        build_walk(i, languages[i % 3], photos, rng)
    total = sum(
        len(yaml.safe_load((p / "questions.yaml").read_text())["questions"])
        for p in (BUILD / "walks").iterdir()
        if p.is_dir()
    )
    print(f"done: {args.walks} walks, {total} questions in {BUILD / 'walks'}")
    _ = io


if __name__ == "__main__":
    main()
