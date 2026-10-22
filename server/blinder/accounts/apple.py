"""Sign in with Apple: check the identity token the iPhone got from Apple.

The app sends Apple's identity token (a JWT signed by Apple) and the raw nonce it made up.
We check, in this order: Apple's signature (Apple's public keys, fetched from
https://appleid.apple.com/auth/keys and cached), the issuer, the audience (our app's bundle
ID, APPLE_AUDIENCE), the expiry, and that the token's nonce is SHA-256(raw nonce) - which
proves this token was made for this sign-in and not copied from somewhere else.
Only then do we trust `sub` (Apple's stable id for this person) and the email.
"""

from __future__ import annotations

import asyncio
import hashlib
import hmac
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any

import jwt

APPLE_ISSUER = "https://appleid.apple.com"
APPLE_KEYS_URL = "https://appleid.apple.com/auth/keys"


class AppleTokenError(Exception):
    """The identity token is not a valid, fresh Apple token for this app and this sign-in."""


@dataclass(frozen=True)
class AppleIdentity:
    sub: str  # Apple's stable user id for this app
    email: str | None  # lowercased; may be a private relay address, or absent on later sign-ins
    email_verified: bool


def nonce_hash(raw_nonce: str) -> str:
    """What the app puts in the Apple request: SHA-256 of the raw nonce, lowercase hex."""
    return hashlib.sha256(raw_nonce.encode()).hexdigest()


class AppleVerifier:
    def __init__(self, audiences: list[str], key_for_token: Callable[[str], Any] | None = None) -> None:
        """`key_for_token` finds the public key that signed a token (tests pass their own)."""
        self.audiences = audiences
        if key_for_token is None:
            client = jwt.PyJWKClient(APPLE_KEYS_URL, cache_keys=True, lifespan=3600, timeout=10)
            key_for_token = lambda token: client.get_signing_key_from_jwt(token).key  # noqa: E731
        self._key_for_token = key_for_token

    @property
    def configured(self) -> bool:
        return bool(self.audiences)

    async def verify(self, identity_token: str, raw_nonce: str) -> AppleIdentity:
        # Fetching Apple's keys is blocking network I/O (cached for an hour): run it in a thread.
        return await asyncio.to_thread(self._verify, identity_token, raw_nonce)

    def _verify(self, identity_token: str, raw_nonce: str) -> AppleIdentity:
        try:
            key = self._key_for_token(identity_token)
            claims = jwt.decode(
                identity_token,
                key,
                algorithms=["RS256"],
                audience=self.audiences,
                issuer=APPLE_ISSUER,
                leeway=30,
                options={"require": ["iss", "aud", "exp", "iat", "sub"]},
            )
        except jwt.PyJWTError as exc:
            raise AppleTokenError(str(exc)) from exc
        if not hmac.compare_digest(str(claims.get("nonce", "")), nonce_hash(raw_nonce)):
            raise AppleTokenError("nonce does not match this sign-in")
        email = claims.get("email")
        return AppleIdentity(
            sub=str(claims["sub"]),
            email=email.strip().lower() if isinstance(email, str) and email.strip() else None,
            email_verified=str(claims.get("email_verified", "")).lower() == "true",
        )
