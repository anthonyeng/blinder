"""Password hashes for email accounts: scrypt from Python's standard library.

Stored as "scrypt$N$r$p$<salt>$<hash>" (base64), so every hash carries its own cost
parameters and the cost can be raised later without breaking existing accounts.
Checking takes about 0.1 s on purpose (it slows down password guessing); call it in a thread.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import secrets
from functools import lru_cache

# OWASP's minimum for scrypt: N=2^14, r=8, p=5 (16 MiB of memory per hash)
N, R, P = 2**14, 8, 5
HASH_BYTES = 32
_MAX_MEMORY = 64 * 1024 * 1024


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    digest = _scrypt(password, salt, N, R, P, HASH_BYTES)
    return f"scrypt${N}${R}${P}${_b64(salt)}${_b64(digest)}"


def verify_password(password: str, stored: str | None) -> bool:
    """Constant-time check. An account without a password (Apple only) never matches."""
    if not stored:
        burn_time(password)
        return False
    try:
        scheme, n, r, p, salt, expected = stored.split("$")
        if scheme != "scrypt":
            return False
        expected_bytes = base64.b64decode(expected)
        digest = _scrypt(password, base64.b64decode(salt), int(n), int(r), int(p), len(expected_bytes))
    except (ValueError, TypeError):
        return False
    return hmac.compare_digest(digest, expected_bytes)


def burn_time(password: str) -> None:
    """Spend as long as a real check, so "no such email" is not faster than "wrong password"
    (otherwise the timing would tell an attacker which emails have accounts)."""
    verify_password(password, _dummy_hash())


@lru_cache(maxsize=1)
def _dummy_hash() -> str:
    return hash_password(secrets.token_urlsafe(16))


def _scrypt(password: str, salt: bytes, n: int, r: int, p: int, length: int) -> bytes:
    return hashlib.scrypt(password.encode(), salt=salt, n=n, r=r, p=p, dklen=length, maxmem=_MAX_MEMORY)


def _b64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")
