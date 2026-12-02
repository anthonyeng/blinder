"""Claude's "what's around" for the family dashboard (docs/API.md, "Item detection").

The phone finds items itself (Apple's YOLOv3 + MobileCLIP, on its Neural Engine) and sends them
with the live video. Every SCENE_INTERVAL_SECONDS, for each account a dashboard is watching
right now, Claude Haiku looks at the newest kept frame plus the phone's latest detections and
writes:
  - a 1-2 sentence summary in the phone's language (what is around and where),
  - up to 8 items with where they are,
  - the vocabulary items the phone should focus on in this kind of place.
Nothing runs for accounts nobody watches, so it costs nothing when no family member looks.
The text passes the same "safe" filter as spoken answers and never identifies people.
"""

from __future__ import annotations

import asyncio
import json
import time
import uuid
from collections.abc import Callable
from datetime import UTC, datetime, timedelta
from typing import Any

from sqlalchemy import select

from blinder.ask.llm import ClaudeClient
from blinder.ask.pipeline import shrink_jpeg_b64
from blinder.ask.safety import SafetyFilter
from blinder.ask.sentences import SentenceSplitter
from blinder.bus import SCENE, Bus, Message
from blinder.config import SHARED_DIR, Settings
from blinder.db.models import Frame
from blinder.db.session import Database
from blinder.logs import get_logger
from blinder.storage.images import ImageStore

log = get_logger(__name__)

_VOCABULARY = json.loads((SHARED_DIR / "vocabulary.json").read_text(encoding="utf-8"))
VOCABULARY: dict[str, dict[str, str]] = {item["id"]: item for item in _VOCABULARY["items"]}
DEFAULT_FOCUS: list[str] = list(_VOCABULARY["default_focus"])

FRESH_FRAME = timedelta(seconds=60)  # older than this, there is nothing current to describe
FRESH_DETECTIONS = 10.0  # seconds
LANGUAGE_NAMES = {"en": "English", "fr": "French", "ar": "Arabic"}

INSTRUCTION = (
    "You help a family member follow what a blind person's phone camera sees right now. "
    "You get the newest camera frame and the items the phone detected by itself. Rules:\n"
    "- summary: 1-2 short sentences, in the language you are told, naming the most useful things "
    "and where they are (left, ahead, right, close, far).\n"
    "- Only what is clearly visible in this frame. Do not guess.\n"
    "- Never say anything is safe or that the way is clear.\n"
    "- Never identify people; you may say a person is present.\n"
    "- items: up to 8, most useful first, named in that language; id = the matching vocabulary id or null.\n"
    "- focus: up to 12 vocabulary ids the phone should keep looking for in this kind of place.\n"
    "Vocabulary ids: " + ", ".join(VOCABULARY)
)

SCHEMA: dict[str, Any] = {
    "type": "object",
    "properties": {
        "summary": {"type": "string"},
        "items": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "name": {"type": "string"},
                    "where": {"type": "string", "enum": ["left", "ahead", "right", "close", "far", "around"]},
                    "id": {"anyOf": [{"type": "string", "enum": list(VOCABULARY)}, {"type": "null"}]},
                },
                "required": ["name", "where", "id"],
                "additionalProperties": False,
            },
        },
        "focus": {"type": "array", "items": {"type": "string", "enum": list(VOCABULARY)}},
    },
    "required": ["summary", "items", "focus"],
    "additionalProperties": False,
}


def where(box: list[float] | None) -> str:
    """left / ahead / right from the horizontal centre of a normalized box."""
    if not box or len(box) != 4:
        return "around"
    centre = (box[0] + box[2]) / 2
    return "left" if centre < 0.35 else "right" if centre > 0.65 else "ahead"


class SceneWatcher:
    def __init__(
        self,
        settings: Settings,
        db: Database,
        images: ImageStore,
        llm: ClaudeClient,
        bus: Bus,
        safety: SafetyFilter,
    ) -> None:
        self.settings = settings
        self.db = db
        self.images = images
        self.llm = llm
        self.bus = bus
        self.safety = safety
        self._detections: dict[uuid.UUID, tuple[float, Message]] = {}  # account -> (received, packet)
        self._focus: dict[uuid.UUID, tuple[list[str], str]] = {}  # account -> (focus ids, at)

    # ------------------------------------------------------------------ inputs from Kafka
    def on_detections(self, message: Message) -> None:
        try:
            user_id = uuid.UUID(str(message["user_id"]))
        except (KeyError, ValueError):
            return
        self._detections[user_id] = (time.monotonic(), message)

    def on_scene(self, scene: Message) -> None:
        try:
            user_id = uuid.UUID(str(scene["user_id"]))
        except (KeyError, ValueError):
            return
        focus = [i for i in scene.get("focus", []) if i in VOCABULARY]
        if focus:
            self._focus[user_id] = (focus, str(scene.get("at")))

    def focus_for(self, user_id: uuid.UUID) -> tuple[list[str], str | None]:
        """What the phone should look for: Claude's latest focus, else the default list."""
        if user_id in self._focus:
            focus, at = self._focus[user_id]
            return focus, at
        return DEFAULT_FOCUS, None

    # ------------------------------------------------------------------ one check
    async def check(self, user_id: uuid.UUID) -> Message | None:
        """One Claude look at this account's scene. None when there is nothing to look at,
        no Claude key, or Claude failed (the dashboard keeps the previous card)."""
        if not self.llm.available:
            return None
        async with self.db.session() as s:
            row = (
                await s.execute(
                    select(Frame.image_key, Frame.captured_at)
                    .where(Frame.user_id == user_id, Frame.captured_at > datetime.now(UTC) - FRESH_FRAME)
                    .order_by(Frame.captured_at.desc())
                    .limit(1)
                )
            ).first()
        if row is None:
            return None
        data = await self.images.get(row.image_key)
        if data is None:
            return None
        image = await asyncio.to_thread(shrink_jpeg_b64, data)

        packet = self._fresh_detections(user_id)
        language = str(packet.get("lang", "en")) if packet else "en"
        if language not in LANGUAGE_NAMES:
            language = "en"
        seen = [
            f"{VOCABULARY[i['id']]['en']} ({where(i.get('box'))}, {float(i.get('conf', 0)):.2f})"
            for i in (packet or {}).get("items", [])
            if isinstance(i, dict) and i.get("id") in VOCABULARY
        ]
        text = f"Write in {LANGUAGE_NAMES[language]}. " + (
            "The phone detected: " + "; ".join(seen[:20]) + "." if seen else "The phone detected nothing."
        )
        data_out = await self.llm.json_task(
            instruction=INSTRUCTION,
            user_text=text,
            schema=SCHEMA,
            max_tokens=400,
            image_b64=image,
            time_limit=8.0,
            purpose="scene",
        )
        if data_out is None:
            return None
        return self._clean(user_id, language, data_out)

    def _fresh_detections(self, user_id: uuid.UUID) -> Message | None:
        entry = self._detections.get(user_id)
        if entry is None or time.monotonic() - entry[0] > FRESH_DETECTIONS:
            return None
        return entry[1]

    def _clean(self, user_id: uuid.UUID, language: str, data: dict[str, Any]) -> Message:
        """The same honesty rules as spoken answers: drop any sentence or item that says 'safe'."""
        splitter = SentenceSplitter()
        sentences = [*splitter.feed(str(data.get("summary", ""))), *splitter.flush()]
        summary = " ".join(s for s in sentences if not self.safety.is_blocked(s))
        items = [
            {
                "id": item.get("id") if item.get("id") in VOCABULARY else None,
                "name": str(item.get("name", ""))[:60],
                "where": item.get("where", "around"),
            }
            for item in data.get("items", [])[:8]
            if isinstance(item, dict) and item.get("name") and not self.safety.is_blocked(str(item["name"]))
        ]
        focus = [i for i in data.get("focus", []) if i in VOCABULARY][:12] or DEFAULT_FOCUS
        return {
            "user_id": str(user_id),
            "at": datetime.now(UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z"),
            "language": language,
            "summary": summary,
            "items": items,
            "focus": focus,
            "model": self.settings.claude_model_fast,
        }

    # ------------------------------------------------------------------ the loop
    async def loop(self, watched: Callable[[], set[uuid.UUID]]) -> None:
        """Every SCENE_INTERVAL_SECONDS: one check per watched account, published on Kafka."""
        while True:
            started = time.monotonic()
            accounts = watched()
            if accounts and self.llm.available:
                results = await asyncio.gather(*(self.check(a) for a in accounts), return_exceptions=True)
                for result in results:
                    if isinstance(result, BaseException):
                        log.warning("scene.check_failed", error=str(result)[:200])
                    elif result is not None:
                        await self.bus.publish(SCENE, result, key=result["user_id"])
            await asyncio.sleep(max(0.5, self.settings.scene_interval_seconds - (time.monotonic() - started)))
