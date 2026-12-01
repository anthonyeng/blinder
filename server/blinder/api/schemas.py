"""Request bodies (validated by Pydantic: lengths, ranges, enums)."""

from __future__ import annotations

import json
import re
import uuid
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

_CONTROL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f]")
_EMAIL = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class LoginBody(_Strict):
    password: str = Field(min_length=1, max_length=200)


class _AccountBody(BaseModel):
    # Not _Strict: passwords are kept exactly as typed (no whitespace stripping).
    model_config = ConfigDict(extra="forbid")


def _email(value: str) -> str:
    value = value.strip().lower()
    if not _EMAIL.match(value):
        raise ValueError("not a valid email address")
    return value


def _optional_name(value: str | None) -> str | None:
    value = _CONTROL.sub(" ", value).strip() if value else None
    return value or None


def _device_name(value: str) -> str:
    value = _CONTROL.sub(" ", value).strip()
    if not value:
        raise ValueError("device_name is empty")
    return value


class SignUpBody(_AccountBody):
    email: str = Field(max_length=254)
    password: str = Field(min_length=8, max_length=200)
    name: str | None = Field(default=None, max_length=120)
    device_name: str = Field(min_length=1, max_length=120)

    _check_email = field_validator("email")(_email)
    _check_name = field_validator("name")(_optional_name)
    _check_device = field_validator("device_name")(_device_name)


class SignInBody(_AccountBody):
    email: str = Field(max_length=254)
    password: str = Field(min_length=1, max_length=200)
    device_name: str = Field(min_length=1, max_length=120)

    _check_email = field_validator("email")(_email)
    _check_device = field_validator("device_name")(_device_name)


class AppleSignInBody(_AccountBody):
    identity_token: str = Field(min_length=20, max_length=8000)
    nonce: str = Field(min_length=16, max_length=200)
    name: str | None = Field(default=None, max_length=120)
    device_name: str = Field(min_length=1, max_length=120)

    _check_name = field_validator("name")(_optional_name)
    _check_device = field_validator("device_name")(_device_name)


class NewPasswordBody(_AccountBody):
    password: str = Field(min_length=8, max_length=200)


class AccountPatchBody(_Strict):
    disabled: bool


class AskBody(_Strict):
    question: str = Field(min_length=1, max_length=500)
    language: str | None = Field(default=None, max_length=10)
    session_id: str | None = Field(default=None, max_length=96, pattern=r"^[A-Za-z0-9_.:\-]+$")
    audio: bool = True
    user_id: uuid.UUID | None = None  # the dashboard says which account's camera; phones ask about their own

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


DangerKind = Literal["sos", "fall", "camera_danger", "not_moving"]
DANGER_DETAILS_MAX_BYTES = 4096
DANGER_SNAPSHOT_MAX_BYTES = 600 * 1024  # decoded JPEG


class DangerAlertBody(BaseModel):
    """The phone says its person may be in danger (docs/API.md "Danger alerts").

    Unknown fields are ignored rather than refused: an SOS must not fail because a newer app
    sends something extra. The snapshot is checked in the route (size, really a JPEG).
    """

    model_config = ConfigDict(extra="ignore", str_strip_whitespace=True)

    kind: DangerKind
    trigger: str | None = Field(default=None, max_length=32)
    details: dict[str, Any] | None = None
    # base64 of at most 600 KB, with a little room for line breaks or a data: URL prefix
    snapshot_jpeg: str | None = Field(default=None, max_length=1_000_000)
    latitude: float | None = Field(default=None, ge=-90, le=90, allow_inf_nan=False)
    longitude: float | None = Field(default=None, ge=-180, le=180, allow_inf_nan=False)
    accuracy_m: float | None = Field(default=None, ge=0, le=10_000_000, allow_inf_nan=False)

    _check_trigger = field_validator("trigger")(_optional_name)

    @field_validator("details")
    @classmethod
    def _details_size(cls, value: dict[str, Any] | None) -> dict[str, Any] | None:
        if value is not None:
            size = len(json.dumps(value, separators=(",", ":"), ensure_ascii=False).encode())
            if size > DANGER_DETAILS_MAX_BYTES:
                raise ValueError("details must be at most 4 KB of JSON")
        return value

    @model_validator(mode="after")
    def _location_pair(self) -> DangerAlertBody:
        if (self.latitude is None) != (self.longitude is None):
            raise ValueError("latitude and longitude come together or not at all")
        return self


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


# ---------------------------------------------------------------------- family (website)
Relationship = Literal["daughter", "son", "partner", "parent", "sibling", "friend", "caregiver", "other"]


class FamilyRegisterBody(_AccountBody):
    name: str = Field(min_length=1, max_length=120)
    email: str = Field(max_length=254)
    password: str = Field(min_length=8, max_length=200)

    _check_email = field_validator("email")(_email)
    _check_name = field_validator("name")(_device_name)


class FamilySignInBody(_AccountBody):
    email: str = Field(max_length=254)
    password: str = Field(min_length=1, max_length=200)

    _check_email = field_validator("email")(_email)


class AddPersonBody(_AccountBody):
    name: str = Field(min_length=1, max_length=120)
    relationship: Relationship | None = None
    email: str = Field(max_length=254)
    password: str = Field(min_length=8, max_length=200)

    _check_email = field_validator("email")(_email)
    _check_name = field_validator("name")(_device_name)


class CheckoutBody(_Strict):
    """Demo checkout: the browser checks the card and sends only its brand and last four digits."""

    card_brand: Literal["visa", "mastercard", "amex", "discover", "other"]
    card_last4: str = Field(pattern=r"^[0-9]{4}$")


class UsualPlace(_Strict):
    name: str = Field(min_length=1, max_length=80)
    note: str | None = Field(default=None, max_length=200)


class ProfileBody(_Strict):
    """The setup survey. Every field is optional so each step can save on its own."""

    preferred_name: str | None = Field(default=None, max_length=80)
    vision: Literal["no_light", "light_only", "low_vision"] | None = None
    mobility_aid: Literal["white_cane", "guide_dog", "both", "none"] | None = None
    languages: list[Literal["en", "fr", "ar"]] | None = Field(default=None, min_length=1, max_length=3)
    voice_speed: float | None = Field(default=None, ge=0.5, le=2.0)
    detail_level: Literal["short", "normal", "detailed"] | None = None
    priorities: (
        list[Literal["crossings", "doors", "obstacles", "signs", "buses", "shops", "people", "stairs"]] | None
    ) = Field(default=None, max_length=8)
    usual_places: list[UsualPlace] | None = Field(default=None, max_length=10)
    notes: str | None = Field(default=None, max_length=1000)
    complete: bool = False
