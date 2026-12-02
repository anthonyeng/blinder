"""Authentication helpers and a small in-memory rate limiter.

- Family members: email + password -> their own signed session cookie (30 days).
- Dashboard: password login -> signed session cookie (JWT, HS256, 12 h), HttpOnly, SameSite=Lax.
- Phone: a random token for each phone signed in to an account; only its SHA-256 hash is stored.
  (Account passwords themselves are scrypt hashes: blinder/accounts/passwords.py.)
- Rate limits are per process (token buckets in memory); enough for one server.
"""

from __future__ import annotations

import hashlib
import hmac
import secrets
import time
import uuid
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta

import jwt

SESSION_COOKIE = "blinder_session"
FAMILY_COOKIE = "blinder_family"  # a family member signed in on the website (not the admin)
FAMILY_SESSION_DAYS = 30
SESSION_HOURS = 12
DEVICE_TOKEN_PREFIX = "blt_"  # noqa: S105 - a prefix, not a secret


def hash_token(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def new_device_token() -> str:
    return DEVICE_TOKEN_PREFIX + secrets.token_urlsafe(32)


def check_password(given: str, expected: str) -> bool:
    return hmac.compare_digest(given.encode(), expected.encode())


def make_session(secret: str) -> str:
    now = datetime.now(UTC)
    return jwt.encode(
        {"sub": "admin", "iat": now, "exp": now + timedelta(hours=SESSION_HOURS)}, secret, algorithm="HS256"
    )


def verify_session(token: str | None, secret: str) -> bool:
    if not token:
        return False
    try:
        claims = jwt.decode(token, secret, algorithms=["HS256"])
    except jwt.PyJWTError:
        return False
    return claims.get("sub") == "admin"


def make_family_session(secret: str, user_id: uuid.UUID) -> str:
    now = datetime.now(UTC)
    return jwt.encode(
        {"sub": f"family:{user_id}", "iat": now, "exp": now + timedelta(days=FAMILY_SESSION_DAYS)},
        secret,
        algorithm="HS256",
    )


def verify_family_session(token: str | None, secret: str) -> uuid.UUID | None:
    """The family member's account id, or None."""
    if not token:
        return None
    try:
        claims = jwt.decode(token, secret, algorithms=["HS256"])
    except jwt.PyJWTError:
        return None
    sub = str(claims.get("sub", ""))
    if not sub.startswith("family:"):
        return None
    try:
        return uuid.UUID(sub.removeprefix("family:"))
    except ValueError:
        return None


@dataclass
class _Bucket:
    tokens: float
    updated: float


class RateLimiter:
    """Token bucket per (rule, key). `allow("login", ip, per_minute=5)`."""

    def __init__(self) -> None:
        self._buckets: dict[tuple[str, str], _Bucket] = {}

    def allow(
        self, rule: str, key: str, *, per_minute: float, burst: float | None = None, cost: float = 1.0
    ) -> bool:
        capacity = burst if burst is not None else max(1.0, per_minute)
        rate = per_minute / 60.0
        now = time.monotonic()
        bucket = self._buckets.get((rule, key))
        if bucket is None:
            bucket = self._buckets[(rule, key)] = _Bucket(capacity, now)
        bucket.tokens = min(capacity, bucket.tokens + (now - bucket.updated) * rate)
        bucket.updated = now
        if bucket.tokens < cost:
            return False
        bucket.tokens -= cost
        if len(self._buckets) > 10_000:  # forget idle keys
            self._buckets = {k: b for k, b in self._buckets.items() if now - b.updated < 3600}
        return True
