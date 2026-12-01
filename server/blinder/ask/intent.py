"""What kind of question is this, and what is the user looking for?

    describe  "What's in front of me?"            -> latest sharp frames
    read      "What did that sign say?"           -> frames with OCR text
    find      "Is there a door?" / "Did I pass a pharmacy?" -> frames matching an object/word

Rule-based, per language, so it is instant and testable. Object words in any of the three
languages go through the lexicon (blinder.ask.lexicon): `targets` are the labels the object
worker stores (so "porte" and "باب" both look for "door") and the image search embeds the
English name ("escalier" and "درج" both search for "a photo of stairs").
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from typing import Literal

from blinder.ask.lexicon import all_ids, concept, find_concepts, fold, with_article
from blinder.ask.textnorm import normalize_for_rules

Intent = Literal["describe", "read", "find"]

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
        "وين",
        "فين",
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
    "ar": r"(هل يوجد|هل هناك|اين|وين|فين|هل رايت|هل مررت|ابحث|هل تري|هل كان)",
}

_TOKEN = re.compile(r"[a-zàâçéèêëîïôûùüÿœæ'0-9-]+|[\u0621-\u064a]+")
_QUOTED = re.compile(r"[\"“«](.+?)[\"”»]")


@dataclass(frozen=True)
class QuestionAnalysis:
    intent: Intent
    targets: list[str] = field(default_factory=list)  # object-detector labels, e.g. ["door"]
    keywords: list[str] = field(default_factory=list)  # content words for the OCR text search
    query_text: str | None = None  # what to embed with SigLIP 2 for search-by-meaning (English)
    # Keywords that name WHAT the text should be about ("pharmacy" in "what did the pharmacy sign
    # say?"). Object words ("door" in "the sign on the door") are not subjects. When a read question
    # has a subject, the OCR text must match it, or we are not sure.
    subject_words: list[str] = field(default_factory=list)
    concepts: list[str] = field(default_factory=list)  # shared/vocabulary.json ids, e.g. ["stairs"]
    understood_by: str = "rules"  # rules | llm (Claude Haiku filled in what the rules missed)


def _strip_article(token: str) -> str:
    # French l' / d' / qu' and the Arabic article ال
    token = re.sub(r"^(l|d|qu|j|n|s|c)'", "", token)
    if len(token) > 4 and token.startswith("ال"):
        token = token[2:]
    return token


def _is_object_word(keyword: str) -> bool:
    """Does this word name a thing the object detectors can box (door, chair, bus ...)?"""
    return any(c.labels for c in find_concepts(keyword))


def semantic_query(intent: Intent, english: list[str], keywords: list[str]) -> str | None:
    """The text SigLIP 2 embeds. English names when we have them: its Arabic is weak."""
    if intent == "describe":
        return None
    if intent == "find":
        if english:
            return "a photo of " + " and ".join(with_article(e) for e in english)
        return "a photo of " + " ".join(keywords[:6]) if keywords else None
    words = english or keywords
    return "a photo of a sign with written text" + (f": {' '.join(words[:6])}" if words else "")


def analyze_question(question: str, language: str | None = None) -> QuestionAnalysis:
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

    concepts = find_concepts(question, language)
    targets = list(dict.fromkeys(label for c in concepts for label in sorted(c.labels)))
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
    if intent == "find" and not targets and not keywords:
        intent = "describe"  # "is there anything?" is really "what do you see?"

    # words of multi-word object names ("feu de circulation", "إشارة مرور") are not subjects either
    object_tokens = {t for c in concepts if c.labels for name in c.names for t in fold(name).split()}
    subjects = [k for k in keywords if fold(k) not in object_tokens and not _is_object_word(k)]
    # Things no detector boxes (a pharmacy, an exit sign) are found by their written name, in any of
    # the three languages: a sign in Beirut may say "PHARMACIE" to someone who asked in Arabic.
    written = [name for c in concepts if not c.labels for name in c.names]
    english = [c.english for c in concepts]
    query_text = semantic_query(intent, english, keywords)
    keywords = list(dict.fromkeys([*keywords[:8], *written]))
    return QuestionAnalysis(
        intent, targets, keywords[:14], query_text, subjects[:4], [c.id for c in concepts]
    )


# ---------------------------------------------------------------- Claude Haiku, when the rules miss
UNDERSTAND_INSTRUCTION = (
    "A blind person asks whether their phone camera saw something. Name the thing they are looking "
    "for in English, as a short noun phrase for an image search (for example 'a piano', 'stairs', "
    "'a bus stop'). Also list the ids from this vocabulary that name the same thing, or an empty list "
    "if none does. Vocabulary ids: " + ", ".join(all_ids())
)
UNDERSTAND_SCHEMA = {
    "type": "object",
    "properties": {
        "english": {"type": "string"},
        "ids": {"type": "array", "items": {"type": "string"}},
    },
    "required": ["english", "ids"],
    "additionalProperties": False,
}


def with_understanding(analysis: QuestionAnalysis, data: dict[str, object]) -> QuestionAnalysis:
    """Merge Claude Haiku's reading of a find question into the rule-based analysis."""
    found = [c for vid in data.get("ids") or [] if isinstance(vid, str) and (c := concept(vid))]  # type: ignore[attr-defined]
    english_raw = data.get("english")
    english = english_raw.strip()[:60] if isinstance(english_raw, str) else ""
    if not found and not english:
        return analysis
    names = [c.english for c in found] or [english]
    targets = list(dict.fromkeys(label for c in found for label in sorted(c.labels)))
    written = [name for c in found if not c.labels for name in c.names]
    keywords = list(dict.fromkeys([*analysis.keywords, *([english] if english else []), *written]))
    return QuestionAnalysis(
        analysis.intent,
        targets or analysis.targets,
        keywords[:14],
        "a photo of " + " and ".join(with_article(n) for n in names),
        analysis.subject_words,
        [c.id for c in found],
        understood_by="llm",
    )
