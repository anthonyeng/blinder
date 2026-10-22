"""Account building blocks: password hashes, Apple identity tokens, and which phones the
ingest is allowed to record (a phone must be signed in to an account that may use Blinder)."""

from __future__ import annotations

import uuid
from datetime import UTC, datetime
from typing import Any

import pytest
from sqlalchemy import update

from blinder.accounts.apple import AppleTokenError, AppleVerifier, nonce_hash
from blinder.accounts.passwords import hash_password, verify_password
from tests.conftest import APPLE_AUDIENCE, TEST_ACCOUNT, make_apple_token


# ---------------------------------------------------------------------- passwords (unit)
def test_password_hash_round_trip() -> None:
    stored = hash_password("correct horse battery")
    assert stored.startswith("scrypt$16384$8$5$")
    assert verify_password("correct horse battery", stored)
    assert not verify_password("correct horse batter", stored)
    assert not verify_password(" correct horse battery", stored)  # passwords are never trimmed


def test_each_hash_has_its_own_salt() -> None:
    assert hash_password("same") != hash_password("same")


def test_no_password_or_a_broken_hash_never_matches() -> None:
    assert not verify_password("anything", None)  # Apple-only account
    assert not verify_password("anything", "")
    assert not verify_password("anything", "bcrypt$whatever")
    assert not verify_password("anything", "scrypt$1$2$3$not-base64$x")


# ---------------------------------------------------------------------- Apple tokens (unit)
def _verifier(key: Any) -> AppleVerifier:
    return AppleVerifier([APPLE_AUDIENCE], key_for_token=lambda _token: key.public_key())


async def test_a_valid_apple_token(apple_key: Any) -> None:
    token = make_apple_token(apple_key, sub="001.abc", raw_nonce="n" * 32, email="Maya@Example.com")
    identity = await _verifier(apple_key).verify(token, "n" * 32)
    assert identity.sub == "001.abc" and identity.email == "maya@example.com" and identity.email_verified


@pytest.mark.parametrize(
    ("change", "raw_nonce"),
    [
        ({}, "a different nonce!!"),
        ({"audience": "com.other.app"}, "n" * 32),
        ({"issuer": "https://example.com"}, "n" * 32),
        ({"expires_in": -300}, "n" * 32),
    ],
)
async def test_apple_tokens_that_must_be_refused(
    apple_key: Any, change: dict[str, Any], raw_nonce: str
) -> None:
    token = make_apple_token(apple_key, sub="001.abc", raw_nonce="n" * 32, **change)
    with pytest.raises(AppleTokenError):
        await _verifier(apple_key).verify(token, raw_nonce)


def test_nonce_hash_is_lowercase_hex_sha256() -> None:
    # What the iPhone puts in the Apple request (CryptoKit SHA256, hex): must match byte for byte.
    assert nonce_hash("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"


def test_no_audience_means_apple_sign_in_is_off() -> None:
    assert not AppleVerifier([]).configured and AppleVerifier([APPLE_AUDIENCE]).configured


# ---------------------------------------------------------------------- which phones are recorded
@pytest.mark.integration
async def test_only_signed_in_phones_of_usable_accounts_are_recorded(services: Any) -> None:
    from blinder.db.models import Device, User
    from blinder.ingest.livekit_source import LiveKitSource

    signed_in = await services.accounts.sign_in("test@blinder.local", "test-password-1", "iPhone 15")
    async with services.db.session() as s:
        device_id = (await s.execute(Device.__table__.select())).first().id
    source = LiveKitSource(services.settings, services.ingest, services.db)
    assert signed_in.token.startswith("blt_")
    assert await source.account_for(f"phone-{device_id}") == (device_id, TEST_ACCOUNT)
    assert await source.account_for("phone-sim") is None  # not a device id
    assert await source.account_for(f"phone-{uuid.uuid4()}") is None  # unknown device
    assert await source.account_for("dashboard-1234") is None

    async with services.db.session() as s:
        await s.execute(update(User).where(User.id == TEST_ACCOUNT).values(disabled_at=datetime.now(UTC)))
    assert await source.account_for(f"phone-{device_id}") is None  # account disabled
    async with services.db.session() as s:
        await s.execute(update(User).where(User.id == TEST_ACCOUNT).values(disabled_at=None))
    await services.accounts.sign_out_device(device_id)
    assert await source.account_for(f"phone-{device_id}") is None  # signed out
