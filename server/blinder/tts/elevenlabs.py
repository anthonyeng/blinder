"""ElevenLabs, proxied by our server (the phone never sees the API key).

- Text-to-speech: streaming endpoint, multilingual Flash model, raw 16-bit PCM at 22 050 Hz,
  so the phone can play chunks the moment they arrive (no MP3 decoding).
- Speech-to-text: Scribe, used only when the phone cannot transcribe a language on device.
- The fixed phrases ("I'm not sure", the apology, "Blinder is ready.") are synthesized once and
  cached on disk, so the "not sure" answer starts playing instantly. GET /api/tts/phrase hands
  them to the phone as WAV ("Blinder is ready." after "Hey Siri, open Blinder").
- Any line the phone says itself (warnings, colours, reading, messages...) can be spoken in the
  same voice through POST /api/tts/say (`say`): each (text, language, voice, style) is recorded once,
  then served from a small in-memory LRU and the data dir, so a repeated line costs no characters.
"""

from __future__ import annotations

import asyncio
import hashlib
import io
import time
import uuid
import wave
from collections import OrderedDict
from collections.abc import AsyncIterator
from pathlib import Path

import httpx

from blinder.config import LANGUAGES, Language, Settings
from blinder.i18n import phrase
from blinder.logs import get_logger
from blinder.usage import record_ai_usage

log = get_logger(__name__)

API_BASE = "https://api.elevenlabs.io"
OUTPUT_FORMAT = "pcm_22050"
AUDIO_FORMAT = "pcm_s16le_22050_mono"  # name used in our NDJSON events (docs/API.md)
SAMPLE_RATE = 22_050
# Recorded when the API starts (warm_cache), so they never wait for ElevenLabs. Cloud mode does not
# warm them (Render's disk is wiped at every deploy): each is recorded the first time it is needed.
CACHED_PHRASES = ("not_sure", "nothing_seen_yet", "error", "ready")

# When ElevenLabs refuses, the voice pauses (available = False) and every answer is text only: the
# phone speaks with its own voice, and no request is retried in a loop. 401 = wrong key or the
# plan's characters are used up ("quota_exceeded"), 402 = payment, 429 = too many requests.
PAUSE_REFUSED_SECONDS = 3600.0  # 401 / 402 / 403 / quota: nothing changes for a while
PAUSE_RATE_LIMITED_SECONDS = 300.0  # 429
PAUSE_FAILED_SECONDS = 60.0  # 5xx, timeouts, network: ElevenLabs is down, do not wait on it each answer

# POST /api/tts/say: free text from the phone, recorded once per (text, language, voice, style).
SAY_MAX_CHARS = 500
SAY_MEMORY_BYTES = 8 * 1024 * 1024  # ~3 minutes of 22 kHz speech in memory, least recently used out first
SAY_DISK_FILES = 3000  # the data dir keeps at most this many lines (oldest removed first)


class TTSError(RuntimeError):
    def __init__(self, message: str, status: int | None = None) -> None:
        super().__init__(message)
        self.status = status


def pause_for(exc: Exception) -> float:
    """How long to stop calling ElevenLabs after this failure."""
    status = getattr(exc, "status", None)
    if status in (401, 402, 403) or "quota" in str(exc).lower():
        return PAUSE_REFUSED_SECONDS
    if status == 429:
        return PAUSE_RATE_LIMITED_SECONDS
    return PAUSE_FAILED_SECONDS


def wav_bytes(pcm: bytes, sample_rate: int = SAMPLE_RATE) -> bytes:
    """Our raw 16-bit little-endian mono PCM in a WAV header, so any player can play it as is."""
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(sample_rate)
        out.writeframes(pcm)
    return buffer.getvalue()


class ElevenLabs:
    def __init__(self, settings: Settings) -> None:
        key = settings.elevenlabs_api_key
        self._key = key.get_secret_value() if key and key.get_secret_value() else None
        self.voice_id = settings.elevenlabs_voice_id
        self.model_id = settings.elevenlabs_model_id
        self.stt_model_id = settings.elevenlabs_stt_model_id
        self.voice_settings = {
            "stability": settings.elevenlabs_stability,
            "similarity_boost": settings.elevenlabs_similarity,
            "style": settings.elevenlabs_style,
            "speed": settings.elevenlabs_speed,
            "use_speaker_boost": settings.elevenlabs_speaker_boost,
        }
        self._http = httpx.AsyncClient(base_url=API_BASE, timeout=httpx.Timeout(15.0, connect=3.0))
        self._cache_dir = settings.data_dir / "tts-cache"
        self._memory: dict[str, bytes] = {}
        self._recording: dict[str, asyncio.Lock] = {}  # one recording per phrase, however many ask
        self._paused_until = 0.0  # time.monotonic(): no ElevenLabs call before this (pause_for)
        self._say_memory: OrderedDict[str, bytes] = OrderedDict()  # LRU of /api/tts/say lines
        self._say_memory_bytes = 0
        self._say_writes = 0

    @property
    def available(self) -> bool:
        return self._key is not None and time.monotonic() >= self._paused_until

    @property
    def paused(self) -> bool:
        return self._key is not None and time.monotonic() < self._paused_until

    @property
    def voice_tag(self) -> str:
        """Names the voice, model and style (X-Blinder-Voice): the phone keys its clip cache on it, so a
        new voice or style is not mixed with clips recorded in the old one."""
        style = "|".join(f"{k}={v}" for k, v in sorted(self.voice_settings.items()))
        return hashlib.sha256(f"{self.voice_id}|{self.model_id}|{style}".encode()).hexdigest()[:12]

    @property
    def paused_seconds(self) -> int:
        """Seconds left in the current pause (0 when not paused), for Retry-After."""
        return max(0, int(self._paused_until - time.monotonic() + 0.999)) if self.paused else 0

    def _pause(self, exc: Exception) -> None:
        seconds = pause_for(exc)
        self._paused_until = time.monotonic() + seconds
        log.warning("tts.paused", seconds=seconds, status=getattr(exc, "status", None), error=str(exc)[:200])

    def _headers(self) -> dict[str, str]:
        assert self._key is not None
        return {"xi-api-key": self._key}

    async def stream_pcm(
        self, text: str, language: Language, purpose: str = "tts", user_id: uuid.UUID | None = None
    ) -> AsyncIterator[bytes]:
        """Yield PCM chunks (always an even number of bytes = whole 16-bit samples)."""
        if not self.available:
            raise TTSError(
                "the ElevenLabs voice is paused" if self.paused else "ELEVENLABS_API_KEY is not set"
            )
        started = time.perf_counter()
        ok = False
        try:
            async for chunk in self._stream_pcm(text, language):
                yield chunk
            ok = True
        except (TTSError, httpx.HTTPError) as exc:
            self._pause(exc)  # text only until the pause ends: the phone speaks itself
            raise
        finally:
            # ElevenLabs bills characters: the admin panel counts them against the plan's allowance.
            record_ai_usage(
                provider="elevenlabs",
                model=self.model_id,
                purpose=purpose,
                user_id=user_id,
                characters=len(text),
                latency_ms=(time.perf_counter() - started) * 1000,
                ok=ok,
            )

    async def _stream_pcm(self, text: str, language: Language) -> AsyncIterator[bytes]:
        body = {
            "text": text,
            "model_id": self.model_id,
            "language_code": language,
            "voice_settings": self.voice_settings,
        }
        async with self._http.stream(
            "POST",
            f"/v1/text-to-speech/{self.voice_id}/stream",
            params={"output_format": OUTPUT_FORMAT},
            json=body,
            headers=self._headers(),
        ) as response:
            if response.status_code != 200:
                detail = (await response.aread())[:300]
                raise TTSError(f"ElevenLabs TTS {response.status_code}: {detail!r}", response.status_code)
            carry = b""
            async for chunk in response.aiter_bytes():
                data = carry + chunk
                cut = len(data) - (len(data) % 2)
                carry = data[cut:]
                if cut:
                    yield data[:cut]

    async def synthesize(
        self, text: str, language: Language, purpose: str = "tts", user_id: uuid.UUID | None = None
    ) -> bytes:
        return b"".join([chunk async for chunk in self.stream_pcm(text, language, purpose, user_id)])

    def _cache_path(self, text: str, language: Language) -> Path:
        # The style is part of the key, so a new style re-records the fixed phrases.
        style = "|".join(f"{k}={v}" for k, v in sorted(self.voice_settings.items()))
        digest = hashlib.sha256(
            f"{self.voice_id}|{self.model_id}|{style}|{language}|{text}".encode()
        ).hexdigest()[:24]
        return self._cache_dir / f"{digest}.pcm"

    async def cached_phrase(self, key: str, language: Language) -> bytes | None:
        """Audio for a fixed phrase, from memory, then disk, then ElevenLabs (once)."""
        text = phrase(key, language)
        path = self._cache_path(text, language)
        if path.name in self._memory:
            return self._memory[path.name]
        if path.exists():
            self._memory[path.name] = path.read_bytes()
            return self._memory[path.name]
        lock = self._recording.setdefault(path.name, asyncio.Lock())
        async with lock:  # two phones asking at once: one recording, both get it
            if path.name in self._memory:
                return self._memory[path.name]
            if not self.available:
                return None
            try:
                audio = await self.synthesize(text, language, purpose="phrase")
            except (TTSError, httpx.HTTPError) as exc:
                log.warning("tts.cache_fill_failed", key=key, language=language, error=str(exc)[:200])
                return None
            self._memory[path.name] = audio  # for the life of the process, even if the disk write fails
            try:
                self._cache_dir.mkdir(parents=True, exist_ok=True)
                path.write_bytes(audio)
            except OSError as exc:
                log.warning("tts.cache_write_failed", error=str(exc)[:200])
            return audio

    # ------------------------------------------------------------------ POST /api/tts/say
    def _say_path(self, text: str, language: Language) -> Path:
        path = self._cache_path(text, language)  # voice, model and style are part of the name
        return path.parent / "say" / path.name

    def _remember_say(self, name: str, audio: bytes) -> None:
        if len(audio) > SAY_MEMORY_BYTES:
            return
        old = self._say_memory.pop(name, None)
        if old is not None:
            self._say_memory_bytes -= len(old)
        self._say_memory[name] = audio
        self._say_memory_bytes += len(audio)
        while self._say_memory_bytes > SAY_MEMORY_BYTES and self._say_memory:
            _, dropped = self._say_memory.popitem(last=False)
            self._say_memory_bytes -= len(dropped)

    def cached_say(self, text: str, language: Language) -> bytes | None:
        """A line recorded before (memory, then disk), without calling ElevenLabs, even while paused."""
        path = self._say_path(text, language)
        audio = self._say_memory.get(path.name)
        if audio is not None:
            self._say_memory.move_to_end(path.name)
            return audio
        try:
            audio = path.read_bytes()
        except OSError:
            return None
        if not audio:
            return None
        self._remember_say(path.name, audio)
        return audio

    def _prune_say_disk(self, folder: Path) -> None:
        try:
            files = sorted(folder.glob("*.pcm"), key=lambda f: f.stat().st_mtime)
            for old in files[: max(0, len(files) - SAY_DISK_FILES)]:
                old.unlink(missing_ok=True)
        except OSError as exc:
            log.warning("tts.say_prune_failed", error=str(exc)[:200])

    async def say(self, text: str, language: Language, user_id: uuid.UUID | None = None) -> bytes:
        """Any line in the server's voice: from the cache, else recorded once by ElevenLabs (counted
        in ai_usage as purpose "say"). Raises TTSError (or httpx.HTTPError) when it cannot."""
        hit = self.cached_say(text, language)
        if hit is not None:
            return hit
        path = self._say_path(text, language)
        lock = self._recording.setdefault(path.name, asyncio.Lock())
        try:
            async with lock:  # the same line asked twice at once: one recording
                hit = self.cached_say(text, language)
                if hit is not None:
                    return hit
                audio = await self.synthesize(text, language, purpose="say", user_id=user_id)
                if not audio:
                    raise TTSError("ElevenLabs sent no audio")
                self._remember_say(path.name, audio)
                try:
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(audio)
                    self._say_writes += 1
                    if self._say_writes % 100 == 0:
                        self._prune_say_disk(path.parent)
                except OSError as exc:
                    log.warning("tts.say_write_failed", error=str(exc)[:200])
                return audio
        finally:
            if not lock.locked():
                self._recording.pop(path.name, None)

    async def warm_cache(self) -> None:
        for key in CACHED_PHRASES:
            for language in LANGUAGES:
                await self.cached_phrase(key, language)

    async def transcribe(
        self, audio: bytes, filename: str, content_type: str, language: Language | None
    ) -> str:
        if not self.available:
            raise TTSError("ELEVENLABS_API_KEY is not set")
        data = {"model_id": self.stt_model_id}
        if language:
            data["language_code"] = language
        started = time.perf_counter()
        response = await self._http.post(
            "/v1/speech-to-text",
            data=data,
            files={"file": (filename, audio, content_type)},
            headers=self._headers(),
            timeout=30.0,
        )
        latency_ms = (time.perf_counter() - started) * 1000
        if response.status_code != 200:
            record_ai_usage(
                provider="elevenlabs", model=self.stt_model_id, purpose="stt", latency_ms=latency_ms, ok=False
            )
            raise TTSError(f"ElevenLabs STT {response.status_code}: {response.text[:300]}")
        result = response.json()
        words = result.get("words") if isinstance(result, dict) else None
        ends = [
            float(w["end"])
            for w in words or []
            if isinstance(w, dict) and isinstance(w.get("end"), int | float)
        ]
        record_ai_usage(
            provider="elevenlabs",
            model=self.stt_model_id,
            purpose="stt",
            audio_seconds=max(ends) if ends else None,
            latency_ms=latency_ms,
        )
        return str(result.get("text", "")).strip()

    async def ping(self) -> bool:
        return self.available

    async def close(self) -> None:
        await self._http.aclose()
