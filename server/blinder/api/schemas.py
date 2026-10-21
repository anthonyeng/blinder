"""Request bodies (validated by Pydantic: lengths, ranges, enums)."""

from __future__ import annotations

import re
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator

_CONTROL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f]")


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class LoginBody(_Strict):
    password: str = Field(min_length=1, max_length=200)


class PairClaimBody(_Strict):
    code: str = Field(pattern=r"^\d{6}$")
    device_name: str = Field(min_length=1, max_length=120)


class AskBody(_Strict):
    question: str = Field(min_length=1, max_length=500)
    language: str | None = Field(default=None, max_length=10)
    session_id: str | None = Field(default=None, max_length=96, pattern=r"^[A-Za-z0-9_.:\-]+$")
    audio: bool = True

    @field_validator("question")
    @classmethod
    def _clean(cls, value: str) -> str:
        value = _CONTROL.sub(" ", value).strip()
        if not value:
            raise ValueError("question is empty")
        return value


class ClientTimingBody(_Strict):
    speech_end_to_first_audio_ms: float | None = Field(default=None, ge=0, le=120_000)
    request_to_first_audio_ms: float | None = Field(default=None, ge=0, le=120_000)
    stt_ms: float | None = Field(default=None, ge=0, le=120_000)


class AlertBody(_Strict):
    kind: Literal["door"]
    confidence: float = Field(ge=0, le=1)
    box: list[float] | None = Field(default=None, min_length=4, max_length=4)
    at: str | None = Field(default=None, max_length=40)
    message: str | None = Field(default=None, max_length=200)

    @field_validator("box")
    @classmethod
    def _box_range(cls, value: list[float] | None) -> list[float] | None:
        if value is not None and not all(-0.01 <= v <= 1.01 for v in value):
            raise ValueError("box values must be normalized 0..1")
        return value


class Ratings(_Strict):
    usefulness: int = Field(ge=1, le=5)
    speed: int = Field(ge=1, le=5)
    clarity: int = Field(ge=1, le=5)
    trust: int = Field(ge=1, le=5)


class FeedbackBody(_Strict):
    consent: Literal[True]  # no consent -> 422, nothing stored
    language: Literal["en", "fr", "ar"]
    alias: str | None = Field(default=None, max_length=40)
    ratings: Ratings
    would_use_again: bool | None = None
    comments: str = Field(default="", max_length=2000)
