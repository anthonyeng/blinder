"""What kind of question is this, and what is the user looking for?

    describe  "What's in front of me?"            -> latest sharp frames
    read      "What did that sign say?"           -> frames with OCR text
    find      "Is there a door?" / "Did I pass a pharmacy?" -> frames matching an object/word

Rule-based, per language, so it is instant and testable. The `targets` are canonical
English object labels that match what the object worker stores (COCO + "door"), so
"porte" and "باب" both look for "door".
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from typing import Literal

from blinder.ask.textnorm import normalize_for_rules

Intent = Literal["describe", "read", "find"]

# canonical label -> words in en / fr / ar (Arabic written normalized: ا for أإآ, ه for ة, ي for ى)
LABEL_SYNONYMS: dict[str, list[str]] = {
    "door": [
        "door",
        "doors",
        "doorway",
        "entrance",
        "porte",
        "portes",
        "entrée",
        "باب",
        "الباب",
        "ابواب",
        "مدخل",
    ],
    "person": [
        "person",
        "people",
        "someone",
        "anybody",
        "anyone",
        "man",
        "woman",
        "personne",
        "personnes",
        "quelqu'un",
        "gens",
        "homme",
        "femme",
        "شخص",
        "اشخاص",
        "احد",
        "رجل",
        "امراه",
        "ناس",
    ],
    "car": ["car", "cars", "vehicle", "voiture", "voitures", "véhicule", "سياره", "سيارات", "مركبه"],
    "bicycle": ["bicycle", "bike", "vélo", "bicyclette", "دراجه", "بسكليت"],
    "motorcycle": [
        "motorcycle",
        "motorbike",
        "scooter",
        "moto",
        "scooter",
        "دراجه ناريه",
        "موتوسيكل",
        "موتو",
    ],
    "bus": ["bus", "autobus", "باص", "حافله", "اوتوبيس"],
    "truck": ["truck", "lorry", "camion", "شاحنه", "كميون"],
    "traffic light": [
        "traffic light",
        "traffic lights",
        "feu",
        "feux",
        "feu rouge",
        "اشاره",
        "اشاره مرور",
        "ضوء المرور",
    ],
    "stop sign": ["stop sign", "panneau stop", "اشاره قف", "قف"],
    "bench": ["bench", "banc", "مقعد", "كنبه"],
    "chair": ["chair", "chairs", "seat", "chaise", "chaises", "siège", "كرسي", "كراسي"],
    "couch": ["couch", "sofa", "canapé", "كنبايه", "صوفا", "اريكه"],
    "dining table": ["table", "tables", "desk", "bureau", "طاوله", "طاولة", "مكتب"],
    "bed": ["bed", "lit", "سرير"],
    "toilet": ["toilet", "toilets", "restroom", "bathroom", "toilettes", "wc", "مرحاض", "حمام", "تواليت"],
    "sink": ["sink", "lavabo", "évier", "مغسله", "مجلى"],
    "refrigerator": ["fridge", "refrigerator", "frigo", "réfrigérateur", "براد", "ثلاجه"],
    "dog": ["dog", "dogs", "chien", "chiens", "كلب", "كلاب"],
    "cat": ["cat", "cats", "chat", "chats", "قطه", "قط", "بسه"],
    "bottle": ["bottle", "bouteille", "زجاجه", "قنينه", "قنينة"],
    "cup": ["cup", "mug", "tasse", "verre", "كوب", "فنجان"],
    "laptop": ["laptop", "computer", "ordinateur", "حاسوب", "لابتوب", "كمبيوتر"],
    "cell phone": ["phone", "cell phone", "mobile", "téléphone", "portable", "هاتف", "تلفون", "موبايل"],
    "tv": ["tv", "television", "screen", "télé", "télévision", "écran", "تلفاز", "تلفزيون", "شاشه"],
    "book": ["book", "books", "livre", "livres", "كتاب", "كتب"],
    "clock": ["clock", "horloge", "pendule", "ساعه حائط", "ساعه"],
    "backpack": ["backpack", "bag", "sac", "sac à dos", "حقيبه", "شنطه"],
    "umbrella": ["umbrella", "parapluie", "مظله", "شمسيه"],
    "suitcase": ["suitcase", "luggage", "valise", "حقيبه سفر"],
    "potted plant": ["plant", "plants", "plante", "plantes", "نبته", "نبات", "زرعه"],
    "fire hydrant": ["fire hydrant", "hydrant", "bouche d'incendie", "حنفيه حريق", "صنبور حريق"],
}

# question words, verbs of seeing/passing and filler that never help a search
# (normalized exactly like the questions, so "على" matches "علي")
_STOPWORDS = {
    normalize_for_rules(w)
    for w in [
        "a",
        "an",
        "the",
        "is",
        "are",
        "was",
        "were",
        "be",
        "been",
        "being",
        "there",
        "here",
        "what",
        "what's",
        "whats",
        "which",
        "who",
        "where",
        "when",
        "how",
        "did",
        "do",
        "does",
        "i",
        "me",
        "my",
        "we",
        "you",
        "your",
        "it",
        "its",
        "this",
        "that",
        "these",
        "those",
        "of",
        "in",
        "on",
        "at",
        "to",
        "for",
        "from",
        "with",
        "and",
        "or",
        "any",
        "some",
        "can",
        "could",
        "see",
        "seen",
        "saw",
        "say",
        "said",
        "says",
        "just",
        "now",
        "earlier",
        "before",
        "front",
        "ahead",
        "tell",
        "please",
        "passed",
        "pass",
        "walked",
        "walk",
        "went",
        "written",
        "anywhere",
        "nearby",
        "around",
        "near",
        "there's",
        "thing",
        "something",
        "anything",
        "everything",
        "again",
        "once",
        "more",
        "le",
        "la",
        "les",
        "un",
        "une",
        "des",
        "du",
        "de",
        "est",
        "sont",
        "était",
        "étaient",
        "il",
        "elle",
        "y",
        "a-t-il",
        "qu'il",
        "quel",
        "quelle",
        "quels",
        "quoi",
        "que",
        "qui",
        "où",
        "je",
        "moi",
        "mon",
        "ma",
        "mes",
        "vous",
        "tu",
        "te",
        "ce",
        "cette",
        "ces",
        "devant",
        "dans",
        "sur",
        "pour",
        "avec",
        "et",
        "ou",
        "vois",
        "voyez",
        "as",
        "avez",
        "dit",
        "passé",
        "passée",
        "passer",
        "viens",
        "vient",
        "venons",
        "plus",
        "tôt",
        "avant",
        "maintenant",
        "est-ce",
        "qu'est-ce",
        "tout",
        "heure",
        "l'heure",
        "vu",
        "vue",
        "voir",
        "disait",
        "indique",
        "indiquait",
        "quelque",
        "part",
        "autour",
        "près",
        "encore",
        "chose",
        "هل",
        "ما",
        "ماذا",
        "من",
        "في",
        "على",
        "عن",
        "الي",
        "الى",
        "اين",
        "كيف",
        "متي",
        "هذا",
        "هذه",
        "ذلك",
        "تلك",
        "هناك",
        "يوجد",
        "امامي",
        "انا",
        "انت",
        "قبل",
        "بعد",
        "الان",
        "رايت",
        "رايتها",
        "رايته",
        "مررت",
        "مررنا",
        "تقول",
        "يقول",
        "قال",
        "كانت",
        "كان",
        "التي",
        "الذي",
        "بها",
        "به",
        "لها",
        "للتو",
        "سابقا",
        "مكتوب",
        "مكتوبا",
        "مكان",
        "اي",
        "بجانب",
        "شيء",
        "قريب",
        "حولي",
        "ايضا",
    ]
}

_STRONG_READ = {
    "en": r"\b(say|says|said|written|write|read|text|words?|letters?|label|menu|number|name)\b",
    "fr": r"\b(dit|disait|écrit|écrite|écrits|lire|lis|texte|mots?|étiquette|menu|numéro|nom|inscription)\b",
    "ar": r"(مكتوب|يقول|تقول|قال|اقرا|النص|نص|كتابه|كلمات|اسم|رقم)",
}
_WEAK_READ = {
    "en": r"\b(sign|signs|poster|notice|plate|board)\b",
    "fr": r"\b(panneau|panneaux|affiche|plaque|enseigne|écriteau)\b",
    "ar": r"(لافته|لوحه|ملصق|يافطه|اعلان)",
}
_FIND = {
    "en": r"\b(is there|are there|do you see an?|can you see an?|where is|where's|where are|did (i|we) pass|"
    r"have you seen|any|find|look for|was there)\b",
    "fr": r"(y a-t-il|est-ce qu'il y a|il y a-t-il|où est|où sont|où se trouve|as-tu vu|avez-vous vu|vois-tu|"
    r"voyez-vous|est-ce que j'ai passé|cherche|trouve)",
    "ar": r"(هل يوجد|هل هناك|اين|هل رايت|هل مررت|ابحث|هل تري|هل كان)",
}

_TOKEN = re.compile(r"[a-zàâçéèêëîïôûùüÿœæ'0-9-]+|[\u0621-\u064a]+")
_QUOTED = re.compile(r"[\"“«](.+?)[\"”»]")


@dataclass(frozen=True)
class QuestionAnalysis:
    intent: Intent
    targets: list[str] = field(default_factory=list)  # canonical object labels, e.g. ["door"]
    keywords: list[str] = field(default_factory=list)  # content words for the OCR text search
    query_text: str | None = None  # what to embed with SigLIP 2 for search-by-meaning
    # Keywords that name WHAT the text should be about ("pharmacy" in "what did the pharmacy sign
    # say?"). Object words ("door" in "the sign on the door") are not subjects. When a read question
    # has a subject, the OCR text must match it, or we are not sure.
    subject_words: list[str] = field(default_factory=list)


def _find_labels(text: str) -> list[str]:
    found: list[str] = []
    for label, words in LABEL_SYNONYMS.items():
        for word in words:
            w = normalize_for_rules(word)
            if re.search(rf"(?<![\w\u0621-\u064a]){re.escape(w)}(?![\w\u0621-\u064a])", text):
                found.append(label)
                break
    return found


def _strip_article(token: str) -> str:
    # French l' / d' / qu' and the Arabic article ال
    token = re.sub(r"^(l|d|qu|j|n|s|c)'", "", token)
    if len(token) > 4 and token.startswith("ال"):
        token = token[2:]
    return token


def analyze_question(question: str) -> QuestionAnalysis:
    text = normalize_for_rules(question)
    quoted = [q.strip() for q in _QUOTED.findall(question) if q.strip()]

    strong_read = any(re.search(p, text) for p in _STRONG_READ.values())
    weak_read = any(re.search(p, text) for p in _WEAK_READ.values())
    find = any(re.search(p, text) for p in _FIND.values())

    if strong_read:
        intent: Intent = "read"
    elif find:
        intent = "find"
    elif weak_read:
        intent = "read"
    else:
        intent = "describe"

    targets = _find_labels(text)
    keywords = quoted + [
        stripped
        for tok in _TOKEN.findall(text)
        if tok not in _STOPWORDS
        and (stripped := _strip_article(tok)) not in _STOPWORDS
        and len(stripped) > 2
        and not re.fullmatch(r"\d+", stripped)
    ]
    # drop intent words ("sign", "say", ...) from the OCR keywords, keep the subject ("pharmacy")
    keywords = [
        k
        for k in dict.fromkeys(keywords)
        if not any(re.fullmatch(p, k) for p in (*_STRONG_READ.values(), *_WEAK_READ.values()))
    ]

    if intent == "describe":
        query_text = None
    elif intent == "find" and targets:
        query_text = "a photo of " + " and ".join(f"a {t}" for t in targets)
    elif intent == "find" and keywords:
        query_text = "a photo of " + " ".join(keywords[:6])
    elif intent == "read":
        query_text = "a photo of a sign with written text" + (
            f": {' '.join(keywords[:6])}" if keywords else ""
        )
    else:
        query_text = question.strip()

    if intent == "find" and not targets and not keywords:
        intent = "describe"  # "is there anything?" is really "what do you see?"
    label_words = {normalize_for_rules(w) for words in LABEL_SYNONYMS.values() for w in words}
    subjects = [k for k in keywords if k not in label_words and normalize_for_rules(k) not in label_words]
    return QuestionAnalysis(intent, targets, keywords[:8], query_text, subjects[:4])
