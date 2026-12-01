"""Object words in English, French and Arabic -> vocabulary ids and detector labels.

"هل مررت بجانب حافلة؟", "Est-ce que j'ai passé un escalier ?" and "Did I pass a bus?" must all
search for the same thing. This module maps the words of a question to:

  - vocabulary ids (shared/vocabulary.json, the items Blinder can name, with EN/FR/AR names),
  - the labels the server's object detectors store for them (COCO names, "door", the Open Images
    "Everyday" labels such as "stairs"), so the object signal of the search can fire, and
  - an English name, because SigLIP 2's text side is far stronger in English than in Arabic.

Matching is rule-based and instant: words are normalized (case, French accents, Arabic diacritics,
alef forms, ta marbuta, alef maqsura), French elision and Arabic clitics (و ف ب ك ل ال) are removed,
and common plural endings are undone (EN -s/-es/-ies, FR -s/-x/-aux, AR -ات/-ين/-ون/-ان). Broken
Arabic plurals (كراسي, مقاعد, ابواب ...) are listed as extra words. Multi-word names ("traffic
light", "إشارة مرور", "sac à dos") are matched before single words, so "دراجة نارية" is a motorcycle,
not a bicycle.
"""

from __future__ import annotations

import json
import re
import unicodedata
from dataclasses import dataclass
from functools import lru_cache

from blinder.ask.textnorm import normalize_for_rules
from blinder.config import REPO_ROOT, SHARED_DIR

EVERYDAY_LABELS = REPO_ROOT / "models" / "apple-detection" / "export" / "everyday_labels.json"

# COCO classes the server's general detector knows that the vocabulary does not list.
# id -> (en, fr, ar); the COCO label is the id with spaces.
COCO_EXTRA: dict[str, tuple[str, str, str]] = {
    "train": ("train", "train", "قطار"),
    "airplane": ("airplane", "avion", "طائرة"),
    "boat": ("boat", "bateau", "قارب"),
    "horse": ("horse", "cheval", "حصان"),
    "sheep": ("sheep", "mouton", "خروف"),
    "cow": ("cow", "vache", "بقرة"),
    "elephant": ("elephant", "éléphant", "فيل"),
    "bear": ("bear", "ours", "دب"),
    "zebra": ("zebra", "zèbre", "حمار وحشي"),
    "giraffe": ("giraffe", "girafe", "زرافة"),
    "tie": ("tie", "cravate", "ربطة عنق"),
    "frisbee": ("frisbee", "frisbee", "قرص طائر"),
    "skis": ("skis", "skis", "زلاجات"),
    "snowboard": ("snowboard", "snowboard", "لوح تزلج"),
    "sports ball": ("ball", "ballon", "كرة"),
    "kite": ("kite", "cerf-volant", "طائرة ورقية"),
    "baseball bat": ("baseball bat", "batte de baseball", "مضرب بيسبول"),
    "baseball glove": ("baseball glove", "gant de baseball", "قفاز بيسبول"),
    "skateboard": ("skateboard", "skateboard", "لوح تزلج بعجلات"),
    "surfboard": ("surfboard", "planche de surf", "لوح ركوب الأمواج"),
    "tennis racket": ("tennis racket", "raquette", "مضرب تنس"),
    "sandwich": ("sandwich", "sandwich", "شطيرة"),
    "broccoli": ("broccoli", "brocoli", "بروكلي"),
    "carrot": ("carrot", "carotte", "جزرة"),
    "hot dog": ("hot dog", "hot-dog", "نقانق"),
    "pizza": ("pizza", "pizza", "بيتزا"),
    "donut": ("donut", "beignet", "دونات"),
    "cake": ("cake", "gâteau", "كعكة"),
    "toaster": ("toaster", "grille-pain", "محمصة"),
    "teddy bear": ("teddy bear", "ours en peluche", "دبدوب"),
    "hair drier": ("hair dryer", "sèche-cheveux", "مجفف شعر"),
}

# Other words people use for the same things: synonyms, informal words and irregular (broken)
# plurals. Regular plurals are handled by the endings rules, so they are not listed here.
EXTRA_WORDS: dict[str, list[str]] = {
    "door": ["doorway", "entrance", "entrée", "ابواب", "مدخل"],
    "person": [
        "people",
        "someone",
        "somebody",
        "anyone",
        "anybody",
        "man",
        "men",
        "woman",
        "women",
        "child",
        "kid",
        "quelqu'un",
        "gens",
        "homme",
        "femme",
        "enfant",
        "اشخاص",
        "احد",
        "رجل",
        "رجال",
        "امراه",
        "نساء",
        "ناس",
        "طفل",
        "اطفال",
    ],
    "car": ["vehicle", "véhicule", "مركبه"],
    "bicycle": ["bike", "bicyclette", "بسكليت"],
    "motorcycle": ["motorbike", "موتوسيكل", "موتو"],
    "bus": ["autobus", "باص", "اوتوبيس"],
    "truck": ["lorry", "كميون"],
    "traffic_light": ["traffic lights", "feu", "feux", "feu rouge", "اشاره المرور", "ضوء المرور"],
    "stop_sign": ["قف"],
    "bench": ["مقاعد", "كنبه"],
    "chair": ["seat", "siège", "كراسي"],
    "couch": ["couch", "كنبايه", "صوفا"],
    "dining_table": ["طاولات"],
    "toilet": ["restroom", "bathroom", "wc", "حمام", "تواليت"],
    "sink": ["lavabo", "مجلى"],
    "refrigerator": ["refrigerator", "frigo", "براد"],
    "dog": ["كلاب"],
    "cat": ["قط", "بسه", "قطط"],
    "bottle": ["قنينه"],
    "cup": ["mug", "فنجان", "اكواب"],
    "laptop": ["computer", "ordinateur", "حاسوب", "لابتوب", "كمبيوتر"],
    "cell_phone": ["cell phone", "mobile", "portable", "تلفون", "موبايل"],
    "tv": ["tv", "screen", "télé", "écran", "تلفزيون", "شاشه"],
    "book": ["كتب"],
    "backpack": ["bag", "sac", "شنطه"],
    "potted_plant": ["plant", "نبات", "زرعه"],
    "fire_hydrant": ["hydrant", "حنفيه حريق"],
    "stairs": [
        "staircase",
        "stairway",
        "steps",
        "escaliers",
        "marches",
        "سلم",
        "سلالم",
        "ادراج",
        "درجات",
    ],
    "trash_can": ["bin", "trash", "garbage can", "دلو قمامه", "حاويه"],
    "shop_sign": ["shop", "store", "magasin", "boutique", "محل", "دكان"],
    "elevator": ["lift"],
    "keys": ["key", "clé", "clef", "مفتاح"],
    "glasses": ["نظاره"],
    "tree": ["اشجار"],
    "window": ["نوافذ", "شباك"],
    "pharmacy": ["chemist"],
    "restroom_sign": ["toilets", "toilettes", "دوره المياه"],
}

# Words that name something in one language but are common words of another ("four" is an oven in
# French and a number in English; "car" means "because" in French). In a question known to be in
# that other language, they only count with their meaning in the question's own language.
FALSE_FRIENDS: dict[str, set[str]] = {
    "en": {"four", "chat", "pain", "lit", "bureau"},
    "fr": {"car", "coin"},
    "ar": set(),
}

_AR_LETTERS = r"ء-ي"
_AR_WORD = re.compile(rf"^[{_AR_LETTERS}]+$")
_TOKEN = re.compile(rf"[a-z0-9'-]+|[{_AR_LETTERS}]+")
_AR_PROCLITICS = ("وال", "فال", "بال", "كال", "لل", "ال", "و", "ف", "ب", "ك", "ل")


@dataclass(frozen=True)
class Concept:
    id: str  # vocabulary id, e.g. "stairs"
    english: str  # English name for the image search, e.g. "stairs"
    names: tuple[str, str, str]  # (en, fr, ar) names, as written in the vocabulary
    labels: frozenset[str]  # object-detector labels that mean this thing (may be empty)


def fold(text: str) -> str:
    """Matching form: Arabic normalization, lower case, French accents removed, apostrophes straight."""
    text = normalize_for_rules(text)
    text = unicodedata.normalize("NFKD", text)
    text = "".join(ch for ch in text if not unicodedata.combining(ch) or "؀" <= ch <= "ۿ")
    return unicodedata.normalize("NFC", text)


def _arabic_forms(word: str) -> set[str]:
    """The word without clitics and with common plural/case endings undone (normalized Arabic)."""
    bases = {word}
    for prefix in _AR_PROCLITICS:
        if word.startswith(prefix) and len(word) - len(prefix) >= 2:
            bases.add(word[len(prefix) :])
            # "وبال", "فبال": a conjunction before a preposition + article
            for inner in ("بال", "ال", "ب", "ل"):
                rest = word[len(prefix) :]
                if prefix in ("و", "ف") and rest.startswith(inner) and len(rest) - len(inner) >= 2:
                    bases.add(rest[len(inner) :])
    forms = set(bases)
    for base in bases:
        if len(base) >= 4 and base.endswith("ات"):
            forms.update({base[:-2] + "ه", base[:-2]})  # sound feminine plural: سيارات -> سياره
        if len(base) >= 4 and base.endswith(("ين", "ون", "ان")):
            forms.add(base[:-2])  # dual / sound masculine plural
        if len(base) >= 4 and base.endswith("ا"):
            forms.add(base[:-1])  # accusative tanween alif: كلبًا -> كلبا -> كلب
    return forms


def _latin_forms(word: str) -> set[str]:
    word = re.sub(r"^(l|d|qu|j|n|s|c)'", "", word)
    forms = {word}
    if len(word) > 3:
        if word.endswith("ies"):
            forms.add(word[:-3] + "y")
        if word.endswith("aux"):
            forms.add(word[:-3] + "al")  # chevaux -> cheval
        if word.endswith("es"):
            forms.add(word[:-2])
        if word.endswith(("s", "x")) and not word.endswith("ss"):
            forms.add(word[:-1])
    return forms


def word_forms(token: str) -> set[str]:
    return _arabic_forms(token) if _AR_WORD.match(token) else _latin_forms(token)


@dataclass(frozen=True)
class _Lexicon:
    concepts: dict[str, Concept]
    words: dict[str, set[tuple[str, str]]]  # folded single word -> {(concept id, language)}
    phrases: list[tuple[re.Pattern[str], str, str]]  # multi-word names, longest first


def _phrase_pattern(phrase: str) -> re.Pattern[str]:
    parts = []
    for word in phrase.split():
        if _AR_WORD.match(word):
            bare = word[2:] if word.startswith("ال") and len(word) > 4 else word
            parts.append(rf"(?:[وفبكل])?(?:ال)?{re.escape(bare)}")
        else:
            parts.append(re.escape(word) + r"s?")
    return re.compile(rf"(?<![\w{_AR_LETTERS}'])" + r"\s+".join(parts) + rf"(?![\w{_AR_LETTERS}])")


def _is_arabic(word: str) -> bool:
    return any("؀" <= ch <= "ۿ" for ch in word)


@lru_cache(maxsize=1)
def lexicon() -> _Lexicon:
    vocabulary = json.loads((SHARED_DIR / "vocabulary.json").read_text(encoding="utf-8"))["items"]
    everyday: dict[str, str] = {}  # vocabulary id -> Everyday detector label
    if EVERYDAY_LABELS.exists():
        data = json.loads(EVERYDAY_LABELS.read_text(encoding="utf-8"))
        everyday = {vid: label for label, vid in data.get("vocab_id", {}).items() if vid}

    concepts: dict[str, Concept] = {}
    entries: list[tuple[str, str, str]] = []  # (word or phrase, concept id, language)
    for item in vocabulary:
        vid = item["id"]
        labels = {label for label in (item.get("coco"), everyday.get(vid)) if label}
        if vid == "door":
            labels.add("door")  # the fine-tuned door detector
        concepts[vid] = Concept(vid, item["en"], (item["en"], item["fr"], item["ar"]), frozenset(labels))
        entries += [(item["en"], vid, "en"), (item["fr"], vid, "fr"), (item["ar"], vid, "ar")]
    for label, (en, fr, ar) in COCO_EXTRA.items():
        vid = label.replace(" ", "_")
        concepts.setdefault(vid, Concept(vid, en, (en, fr, ar), frozenset({label})))
        entries += [(en, vid, "en"), (fr, vid, "fr"), (ar, vid, "ar")]
    for vid, words in EXTRA_WORDS.items():
        if vid in concepts:
            entries += [(w, vid, "ar" if _is_arabic(w) else "latin") for w in words]

    single: dict[str, set[tuple[str, str]]] = {}
    phrases: dict[str, set[tuple[str, str]]] = {}
    for text, vid, language in entries:
        folded = fold(text)
        if not folded:
            continue
        if " " in folded:
            phrases.setdefault(folded, set()).add((vid, language))
        else:
            single.setdefault(folded, set()).add((vid, language))
    compiled = [
        (_phrase_pattern(phrase), vid, language)
        for phrase in sorted(phrases, key=len, reverse=True)
        for vid, language in sorted(phrases[phrase])
    ]
    return _Lexicon(concepts, single, compiled)


def concept(vid: str) -> Concept | None:
    return lexicon().concepts.get(vid)


def all_ids() -> list[str]:
    return sorted(lexicon().concepts)


def find_concepts(question: str, language: str | None = None) -> list[Concept]:
    """Every vocabulary thing named in the question, in the order they appear."""
    lex = lexicon()
    text = fold(question)
    false_friends = FALSE_FRIENDS.get(language or "", set())
    found: list[tuple[int, str]] = []
    # 1. multi-word names first; their words are then masked so they are not matched again
    for pattern, vid, _language in lex.phrases:
        for m in pattern.finditer(text):
            found.append((m.start(), vid))
            text = text[: m.start()] + " " * (m.end() - m.start()) + text[m.end() :]
    # 2. single words: the word itself, or else with clitics and plural endings undone
    for m in _TOKEN.finditer(text):
        token = m.group(0).strip("'-")
        if not token:
            continue
        forms = [token] if token in lex.words else sorted(word_forms(token))
        for form in forms:
            for vid, entry_language in lex.words.get(form, ()):
                if token in false_friends and entry_language not in (language, "latin", "ar"):
                    continue
                found.append((m.start(), vid))
    ordered = [vid for _, vid in sorted(found)]
    return [lex.concepts[vid] for vid in dict.fromkeys(ordered)]


def with_article(english: str) -> str:
    """ "a door", "an oven", "stairs" (plural names take no article)."""
    if english.lower().startswith(("a ", "an ", "the ", "some ")):
        return english
    if english.endswith("s") and not english.endswith(("ss", "us")):
        return english
    return ("an " if english[0] in "aeiou" else "a ") + english
