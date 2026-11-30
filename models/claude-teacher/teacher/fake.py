"""A stand-in for the Claude API: canned answers + estimated usage, no network, no key.

Used by the unit tests and by `--dry-run`. It goes through the same request builders,
parsers and cost tracker as the real transport, so only the HTTP call is fake.
Usage numbers are estimates (image tokens ~ w*h/750, text ~ chars/4), so dry-run costs are
an estimate, clearly labelled as such.
"""

from __future__ import annotations

import base64
import io
import json
import re
from dataclasses import dataclass, field
from types import SimpleNamespace
from typing import Any

from PIL import Image

# Canned NAME answers for the three --dry-run photos (models/door-yolo/data/images/val),
# written by looking at the photos. Any other image gets GENERIC_OBJECTS.
CANNED_OBJECTS: dict[str, list[dict[str, str]]] = {
    "00794645d77184eb": [
        {"name": "garage door", "detail": "white, panelled, closed", "where": "centre right"},
        {"name": "shed", "detail": "corrugated metal, beige", "where": "centre"},
        {"name": "drain pipe", "detail": "white downpipe", "where": "centre, on the shed corner"},
        {"name": "window", "detail": "", "where": "top right, on the brick building"},
        {"name": "balcony railing", "detail": "black wrought iron", "where": "top right"},
        {"name": "wall lamp", "detail": "lit", "where": "top right corner"},
        {"name": "metal fence", "detail": "black chain-link", "where": "left edge"},
        {"name": "door handle", "detail": "on the garage door", "where": "centre right"},
    ],
    "01b95ffb7ee0752c": [
        {"name": "airplane", "detail": "B-17 bomber, olive green", "where": "fills the photo"},
        {"name": "painted lettering", "detail": "\"Memphis Belle\"", "where": "centre right"},
        {"name": "window", "detail": "", "where": "several along the fuselage"},
        {"name": "cockpit", "detail": "", "where": "top left"},
        {"name": "nose cone", "detail": "clear plexiglass", "where": "right"},
        {"name": "machine gun", "detail": "", "where": "bottom right"},
        {"name": "propeller", "detail": "red", "where": "right edge"},
    ],
    "02608695ddead637": [
        {"name": "archway", "detail": "brick", "where": "centre"},
        {"name": "handrail", "detail": "metal", "where": "two, left and right walls"},
        {"name": "wall lantern", "detail": "black", "where": "centre, far wall"},
        {"name": "gate", "detail": "black iron, open", "where": "left side of the courtyard"},
        {"name": "wall niche", "detail": "statue inside", "where": "centre, far wall"},
        {"name": "door", "detail": "", "where": "right side of the courtyard"},
        {"name": "watermark", "detail": "\"D Monk 2014\"", "where": "bottom right corner"},
    ],
}
GENERIC_OBJECTS = [
    {"name": "door", "detail": "", "where": "centre"},
    {"name": "window", "detail": "", "where": "top"},
    {"name": "sign", "detail": "", "where": "left"},
]

# Canned VERIFY answers: default "yes"; these exercise the "no" and "it's actually X" paths.
CANNED_VERDICTS: dict[str, dict[str, tuple[str, str]]] = {
    "00794645d77184eb": {"metal fence": ("no", ""), "shed": ("other", "garage")},
    "01b95ffb7ee0752c": {"cockpit": ("other", "cockpit window"), "machine gun": ("no", "")},
    "02608695ddead637": {"gate": ("other", "iron gate"), "watermark": ("no", "")},
}

_CROP_RE = re.compile(r'^Crop (\d+): is this a "(.*)"\?$')


def _image_tokens(b64: str) -> int:
    with Image.open(io.BytesIO(base64.b64decode(b64))) as im:
        w, h = im.size
    return max(1, round(w * h / 750))


def estimate_input_tokens(params: dict[str, Any]) -> int:
    tokens = sum(len(b["text"]) for b in params["system"]) // 4
    for block in params["messages"][0]["content"]:
        if block["type"] == "text":
            tokens += len(block["text"]) // 4 + 2
        elif block["type"] == "image":
            tokens += _image_tokens(block["source"]["data"])
    return tokens + 10


@dataclass
class FakeTransport:
    """`tag` is "<image stem>:name" or "<image stem>:verify"."""

    objects: dict[str, list[dict[str, str]]] = field(default_factory=lambda: dict(CANNED_OBJECTS))
    verdicts: dict[str, dict[str, tuple[str, str]]] = field(default_factory=lambda: dict(CANNED_VERDICTS))
    refuse: set[str] = field(default_factory=set)  # image stems to answer with stop_reason "refusal"
    thinking_tokens: int = 150  # rough adaptive-thinking overhead at low effort, billed as output
    sent: list[dict[str, Any]] = field(default_factory=list)

    async def send(self, params: dict[str, Any], *, use_fallback: bool, tag: str) -> Any:
        self.sent.append({"params": params, "use_fallback": use_fallback, "tag": tag})
        stem, _, phase = tag.rpartition(":")
        if stem in self.refuse:
            return self._message(params, "", "refusal")
        if phase == "name":
            body = {"objects": self.objects.get(stem, GENERIC_OBJECTS)}
        else:
            answers = []
            overrides = self.verdicts.get(stem, {})
            for block in params["messages"][0]["content"]:
                m = _CROP_RE.match(block.get("text", "")) if block["type"] == "text" else None
                if m:
                    verdict, correct = overrides.get(m.group(2), ("yes", ""))
                    answers.append({"crop": int(m.group(1)), "verdict": verdict, "correct_name": correct})
            body = {"answers": answers}
        return self._message(params, json.dumps(body), "end_turn")

    def _message(self, params: dict[str, Any], text: str, stop_reason: str) -> Any:
        usage = SimpleNamespace(
            input_tokens=estimate_input_tokens(params),
            output_tokens=len(text) // 3 + self.thinking_tokens,
            cache_read_input_tokens=0,
            cache_creation_input_tokens=0,
        )
        content = [SimpleNamespace(type="text", text=text)] if text else []
        return SimpleNamespace(
            content=content, stop_reason=stop_reason, stop_details=None, model=params["model"], usage=usage
        )
