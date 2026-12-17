"""Bearer-token auth shared by the REST API and the MCP endpoint.

Tokens are HMAC-SHA256 signed: ``v1.<b64 user>.<expiry>.<b64 sig>``. The signing
key (AUTH_SECRET) is injected by ECS from Secrets Manager. Demo tokens can be
minted through ``POST /api/auth/demo-token`` only when DEMO_AUTH=true (local and
dev); otherwise operators mint tokens with ``aiplatform issue-token``.

Integration point: replace :func:`verify_token` with Google ID-token
verification (Google Sign-In in the reference architecture) when a client ID is
available; every caller only depends on the returned user id.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import re
import time
from contextvars import ContextVar

from fastapi import Header, HTTPException, status

from .config import get_settings

_USER_RE = re.compile(r"^[A-Za-z0-9_.@-]{1,64}$")
current_user: ContextVar[str | None] = ContextVar("current_user", default=None)


class AuthError(Exception):
    pass


def _b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def _unb64(data: str) -> bytes:
    return base64.urlsafe_b64decode(data + "=" * (-len(data) % 4))


def _key() -> bytes:
    secret = get_settings().auth_secret
    if len(secret) < 32:
        raise AuthError("AUTH_SECRET must be at least 32 characters")
    return secret.encode()


def issue_token(user_id: str, ttl_seconds: int | None = None) -> str:
    if not _USER_RE.match(user_id):
        raise AuthError("invalid user id")
    expiry = int(time.time()) + (ttl_seconds or get_settings().token_ttl_seconds)
    body = f"v1.{_b64(user_id.encode())}.{expiry}"
    sig = hmac.new(_key(), body.encode(), hashlib.sha256).digest()
    return f"{body}.{_b64(sig)}"


def verify_token(token: str) -> str:
    try:
        version, user_b64, expiry, sig = token.split(".")
    except ValueError as exc:
        raise AuthError("malformed token") from exc
    if version != "v1":
        raise AuthError("unsupported token version")
    body = f"{version}.{user_b64}.{expiry}"
    expected = hmac.new(_key(), body.encode(), hashlib.sha256).digest()
    if not hmac.compare_digest(expected, _unb64(sig)):
        raise AuthError("bad signature")
    if int(expiry) < time.time():
        raise AuthError("token expired")
    return _unb64(user_b64).decode()


def user_from_authorization(value: str | None) -> str:
    if not value or not value.lower().startswith("bearer "):
        raise AuthError("missing bearer token")
    return verify_token(value[7:].strip())


async def require_user(authorization: str | None = Header(default=None)) -> str:
    """FastAPI dependency: returns the authenticated user id."""
    try:
        return user_from_authorization(authorization)
    except AuthError as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=str(exc),
            headers={"WWW-Authenticate": "Bearer"},
        ) from exc
