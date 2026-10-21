"""Authentication helpers and a small in-memory rate limiter.

- Dashboard: password login -> signed session cookie (JWT, HS256, 12 h), HttpOnly, SameSite=Lax.
- Phone: random device token from pairing; only its SHA-256 hash is stored.
- Rate limits are per process (token buckets in memory); enough for one server.
"""

from __future__ import annotations

import hashlib
import hmac
import secrets
import time
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta

import jwt

SESSION_COOKIE = "blinder_session"
SESSION_HOURS = 12
DEVICE_TOKEN_PREFIX = "blt_"  # noqa: S105 - a prefix, not a secret


def hash_token(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def new_device_token() -> str:
    return DEVICE_TOKEN_PREFIX + secrets.token_urlsafe(32)


def hash_pairing_code(code: str, secret: str) -> str:
    return hmac.new(secret.encode(), code.encode(), hashlib.sha256).hexdigest()


def new_pairing_code() -> str:
    return f"{secrets.randbelow(1_000_000):06d}"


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


@dataclass
class _Bucket:
    tokens: float
    updated: float


class RateLimiter:
    """Token bucket per (rule, key). `allow("login", ip, per_minute=5)`."""

    def __init__(self) -> None:
        self._buckets: dict[tuple[str, str], _Bucket] = {}

    def allow(self, rule: str, key: str, *, per_minute: float, burst: float | None = None) -> bool:
        capacity = burst if burst is not None else max(1.0, per_minute)
        rate = per_minute / 60.0
        now = time.monotonic()
        bucket = self._buckets.get((rule, key))
        if bucket is None:
            bucket = self._buckets[(rule, key)] = _Bucket(capacity, now)
        bucket.tokens = min(capacity, bucket.tokens + (now - bucket.updated) * rate)
        bucket.updated = now
        if bucket.tokens < 1.0:
            return False
        bucket.tokens -= 1.0
        if len(self._buckets) > 10_000:  # forget idle keys
            self._buckets = {k: b for k, b in self._buckets.items() if now - b.updated < 3600}
        return True
