"""French and Arabic names for YOLOE-Blinder's labels → ios-app/Blinder/Resources/open_vocabulary.json.

The phone names what YOLOE-Blinder finds in the app language (English, French or Arabic). 161 of the 1,360
labels are the same thing as an item of shared/vocabulary.json (`vocab_id` in export/yoloe_labels.json): the
app uses that id and its hand-checked names. Every other label gets a stable snake_case id made from the label
("phone charger" → `phone_charger`, "bow (weapon)" → `bow_weapon`, "café" → `cafe`; the app computes the same
id in Detection/OpenVocabulary.swift) and its names come from this file:

    {"phone_charger": {"en": "phone charger", "fr": "...", "ar": "..."}, ...}

The names are written by Claude Haiku 5.5 in batches of 100 labels per request, with structured JSON output
(output_config json_schema), low effort; names that fail the script check are asked again at medium,
then high effort. ANTHROPIC_API_KEY is read from ~/blinder/.env at run time (never
printed). The script prints the token usage and the cost; the whole list costs a few cents.

    # any Python with the anthropic SDK, e.g. the server's venv:
    ../../server/.venv/bin/python translate_labels.py            # writes the JSON
    ../../server/.venv/bin/python translate_labels.py --check    # ids only, no API calls
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import unicodedata
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
LABELS = HERE / "export" / "yoloe_labels.json"
VOCABULARY = ROOT / "shared" / "vocabulary.json"
OUT = ROOT / "ios-app" / "Blinder" / "Resources" / "open_vocabulary.json"

MODEL = "claude-haiku-5-5"
BATCH = 100
# Claude Haiku 5.5, prompts ≤ 100K tokens: $0.10 / $0.50 per million input / output tokens.
PRICE_IN, PRICE_OUT = 0.10 / 1e6, 0.50 / 1e6
BUDGET = 0.25
# Low effort for the first pass; names rejected by clean() are asked again with more thinking.
EFFORTS = ["low", "medium", "high"]

SYSTEM = """You translate object names for Blinder, an iPhone app for blind and low-vision people. The phone's \
camera detects objects and the app shows and speaks their names in English, French or Arabic.

For each English object name, write the name a native speaker would naturally use for that everyday object:
- "fr": French, lower case (except proper nouns), with the article left out ("chaise", not "la chaise").
- "ar": Modern Standard Arabic, short and common, no diacritics (tashkeel), no article unless it is part of the \
usual name. Arabic script only: write a borrowed word in Arabic letters (milkshake → ميلك شيك, \
tequila → تكيلا), never in Latin letters; only acronyms such as USB stay as they are.
- Keep it short: a name, not a definition. When the English has a disambiguation in parentheses, e.g. \
"bow (weapon)" or "salmon (food)", translate the right sense and keep a short parenthesis only when the bare \
word would be ambiguous in that language.
- Pick the sense an object detector would see in a photo (a physical thing).

Examples from the app's own list: person → personne / شخص; light switch → interrupteur / مفتاح الإضاءة; \
shopping cart → chariot / عربة تسوق; taxi → taxi / سيارة أجرة; umbrella → parapluie / مظلة.

Return every input id exactly once."""

SCHEMA = {
    "type": "object",
    "properties": {
        "items": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "id": {"type": "string"},
                    "fr": {"type": "string"},
                    "ar": {"type": "string"},
                },
                "required": ["id", "fr", "ar"],
                "additionalProperties": False,
            },
        }
    },
    "required": ["items"],
    "additionalProperties": False,
}


def snake_id(label: str) -> str:
    """The stable id of a label that is not in shared/vocabulary.json (mirrors OpenVocabulary.snakeID)."""
    folded = "".join(c for c in unicodedata.normalize("NFKD", label) if not unicodedata.combining(c))
    return re.sub(r"[^a-z0-9]+", "_", folded.lower()).strip("_")


def open_labels() -> dict[str, str]:
    """id → English label, for the labels the app names from open_vocabulary.json."""
    labels = json.loads(LABELS.read_text())
    vocab_ids = {item["id"] for item in json.loads(VOCABULARY.read_text())["items"]}
    out: dict[str, str] = {}
    for label in labels["labels"]:
        if labels["vocab_id"].get(label):
            continue
        id_ = snake_id(label)
        if not id_ or id_ in out or id_ in vocab_ids:
            sys.exit(f"id clash for {label!r} → {id_!r}")
        out[id_] = label
    return out


TASHKEEL = re.compile("[\u064B-\u0652\u0670]")


def clean(names: dict[str, str]) -> dict[str, str] | None:
    """Trimmed names without Arabic diacritics, or None when a name is unusable: empty, Arabic letters in the
    French, or lower-case Latin letters in the Arabic (half-transliterated words such as "تequila"; upper-case
    acronyms such as "USB" are fine)."""
    fr, ar = names.get("fr", "").strip(), TASHKEEL.sub("", names.get("ar", "")).strip()
    if not fr or not ar or re.search("[\u0600-\u06FF]", fr) or re.search("[a-z]", ar):
        return None
    return {"fr": fr, "ar": ar}


def load_key() -> str:
    for line in (ROOT / ".env").read_text().splitlines():
        if line.startswith("ANTHROPIC_API_KEY="):
            key = line.split("=", 1)[1].strip().strip('"').strip("'")
            if key:
                return key
    sys.exit("ANTHROPIC_API_KEY is not set in .env")


def translate(client, batch: dict[str, str], effort: str) -> tuple[dict[str, dict[str, str]], int, int]:
    lines = "\n".join(f"{id_}\t{label}" for id_, label in batch.items())
    response = client.messages.create(
        model=MODEL,
        max_tokens=16000,
        system=SYSTEM,
        messages=[{"role": "user", "content": f"id<TAB>English name:\n{lines}"}],
        output_config={"effort": effort, "format": {"type": "json_schema", "schema": SCHEMA}},
    )
    if response.stop_reason != "end_turn":
        print(f"  stop_reason {response.stop_reason}", file=sys.stderr)
    text = next((block.text for block in response.content if block.type == "text"), "{}")
    try:
        rows = json.loads(text)["items"]
    except (json.JSONDecodeError, KeyError):
        rows = []
    names = {row["id"]: clean(row) for row in rows if row.get("id") in batch}
    names = {id_: value for id_, value in names.items() if value}
    return names, response.usage.input_tokens, response.usage.output_tokens


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true", help="print the id counts, call nothing")
    parser.add_argument("--fresh", action="store_true", help="ignore the existing file (default: keep its valid names)")
    args = parser.parse_args()

    todo = open_labels()
    print(f"{len(todo)} labels need names ({json.loads(LABELS.read_text())['count']} in the model)")
    if args.check:
        return

    import anthropic

    client = anthropic.Anthropic(api_key=load_key())
    names: dict[str, dict[str, str]] = {}
    if OUT.exists() and not args.fresh:
        for id_, value in json.loads(OUT.read_text()).items():
            if id_ in todo and (kept := clean(value)):
                names[id_] = kept
        print(f"kept {len(names)} valid names from {OUT.name}")
    tokens_in = tokens_out = 0

    def cost() -> float:
        return tokens_in * PRICE_IN + tokens_out * PRICE_OUT

    for attempt in range(len(EFFORTS)):
        missing = [id_ for id_ in todo if id_ not in names]
        if not missing:
            break
        for start in range(0, len(missing), BATCH):
            if cost() > BUDGET:
                sys.exit(f"stopped: ${cost():.4f} spent, over the ${BUDGET} budget")
            batch = {id_: todo[id_] for id_ in missing[start : start + BATCH]}
            got, used_in, used_out = translate(client, batch, EFFORTS[attempt])
            names.update(got)
            tokens_in += used_in
            tokens_out += used_out
            print(f"  pass {attempt + 1}, batch {start // BATCH + 1}: {len(got)}/{len(batch)} named, "
                  f"total ${cost():.4f}")

    missing = [id_ for id_ in todo if id_ not in names]
    if missing:
        sys.exit(f"{len(missing)} labels still have no names: {missing[:10]}")

    # Exactly {id: {en, fr, ar}} (provenance: this docstring and the README).
    OUT.write_text(json.dumps({id_: {"en": todo[id_], **names[id_]} for id_ in todo},
                              ensure_ascii=False, indent=1) + "\n")
    print(f"wrote {OUT.relative_to(ROOT)}: {len(todo)} items")
    print(f"tokens: {tokens_in} in, {tokens_out} out → cost ${cost():.4f} ({MODEL})")


if __name__ == "__main__":
    main()
