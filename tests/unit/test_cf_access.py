"""Cloudflare Access JWT の検証（DB 不要の単体テスト）。"""

from __future__ import annotations

import json
import time
import urllib.error

import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import rsa
from jwt import PyJWKSet
from jwt.algorithms import RSAAlgorithm

from rihrp import cf_access
from rihrp.config import Settings
from rihrp.errors import ApiError

TEAM = "team.example.com"
AUD = "aud-123"
ISS = f"https://{TEAM}"


def make_key(kid: str = "kid-1"):
    private_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    jwk = json.loads(RSAAlgorithm.to_jwk(private_key.public_key()))
    jwk.update({"kid": kid, "alg": "RS256", "use": "sig"})
    return private_key, PyJWKSet.from_dict({"keys": [jwk]})


def make_settings(**overrides) -> Settings:
    values = {
        "trust_cf_access": True,
        "cf_access_team_domain": TEAM,
        "cf_access_aud": AUD,
        "cf_access_allowed_emails": "editor@example.com",
        "cf_access_loopback_only": False,
    }
    values.update(overrides)
    return Settings(**values)


def make_token(private_key, *, kid: str = "kid-1", email: str = "editor@example.com", **claims):
    now = int(time.time())
    payload = {
        "aud": AUD,
        "iss": ISS,
        "email": email,
        "sub": "user-1",
        "iat": now,
        "exp": now + 300,
    }
    payload.update(claims)
    return jwt.encode(payload, private_key, algorithm="RS256", headers={"kid": kid})


@pytest.fixture(autouse=True)
def clear_cache():
    cf_access._jwks_cache.clear()
    yield
    cf_access._jwks_cache.clear()


def test_verify_assertion_accepts_valid_token(monkeypatch):
    private_key, jwks = make_key()
    monkeypatch.setattr(cf_access, "_fetch_jwks", lambda _settings: jwks)

    claims = cf_access.verify_assertion(make_token(private_key), make_settings())

    assert claims["email"] == "editor@example.com"
    assert claims["aud"] == AUD


def test_verify_assertion_rejects_wrong_audience(monkeypatch):
    private_key, jwks = make_key()
    monkeypatch.setattr(cf_access, "_fetch_jwks", lambda _settings: jwks)

    with pytest.raises(ApiError) as excinfo:
        cf_access.verify_assertion(make_token(private_key, aud="other-aud"), make_settings())

    assert excinfo.value.status_code == 401
    assert excinfo.value.code == "access_assertion_invalid"


def test_verify_assertion_rejects_wrong_issuer(monkeypatch):
    private_key, jwks = make_key()
    monkeypatch.setattr(cf_access, "_fetch_jwks", lambda _settings: jwks)

    with pytest.raises(ApiError):
        cf_access.verify_assertion(
            make_token(private_key, iss="https://evil.example.com"), make_settings()
        )


def test_verify_assertion_rejects_expired_token(monkeypatch):
    private_key, jwks = make_key()
    monkeypatch.setattr(cf_access, "_fetch_jwks", lambda _settings: jwks)

    with pytest.raises(ApiError):
        cf_access.verify_assertion(
            make_token(private_key, exp=int(time.time()) - 60), make_settings()
        )


def test_verify_assertion_rejects_forged_signature(monkeypatch):
    _, jwks = make_key()
    other_key, _ = make_key()
    monkeypatch.setattr(cf_access, "_fetch_jwks", lambda _settings: jwks)

    with pytest.raises(ApiError):
        cf_access.verify_assertion(make_token(other_key), make_settings())


def test_verify_assertion_rejects_unknown_kid(monkeypatch):
    private_key, jwks = make_key()
    monkeypatch.setattr(cf_access, "_fetch_jwks", lambda _settings: jwks)

    with pytest.raises(ApiError):
        cf_access.verify_assertion(make_token(private_key, kid="unknown"), make_settings())


def test_verify_assertion_requires_configuration():
    with pytest.raises(ApiError) as excinfo:
        cf_access.verify_assertion("token", make_settings(cf_access_aud=""))
    assert excinfo.value.status_code == 503


def test_allowed_emails_parsing():
    settings = make_settings(cf_access_allowed_emails=" A@example.com, b@example.com ,, ")
    assert cf_access.allowed_emails(settings) == {"a@example.com", "b@example.com"}


def test_email_allowed_supports_domain_suffix():
    settings = make_settings(cf_access_allowed_emails="a@example.com,@mirai-const.co.jp")
    assert cf_access.email_allowed(settings, "a@example.com") is True
    assert cf_access.email_allowed(settings, "person@mirai-const.co.jp") is True
    assert cf_access.email_allowed(settings, "PERSON@MIRAI-CONST.CO.JP") is True
    # サブドメインは許可しない
    assert cf_access.email_allowed(settings, "person@sub.mirai-const.co.jp") is False
    # 別ドメインの個人メールは許可しない
    assert cf_access.email_allowed(settings, "person@example.com") is False
    assert cf_access.email_allowed(settings, "") is False


def test_verify_assertion_rejects_alg_none(monkeypatch):
    _, jwks = make_key()
    monkeypatch.setattr(cf_access, "_fetch_jwks", lambda _settings: jwks)
    now = int(time.time())
    token = jwt.encode(
        {"aud": AUD, "iss": ISS, "email": "editor@example.com", "iat": now, "exp": now + 300},
        None,
        algorithm="none",
    )

    with pytest.raises(ApiError) as excinfo:
        cf_access.verify_assertion(token, make_settings())
    assert excinfo.value.status_code == 401


def test_verify_assertion_rejects_hs256(monkeypatch):
    _, jwks = make_key()
    monkeypatch.setattr(cf_access, "_fetch_jwks", lambda _settings: jwks)
    now = int(time.time())
    token = jwt.encode(
        {"aud": AUD, "iss": ISS, "email": "editor@example.com", "iat": now, "exp": now + 300},
        "secret",
        algorithm="HS256",
    )

    with pytest.raises(ApiError) as excinfo:
        cf_access.verify_assertion(token, make_settings())
    assert excinfo.value.status_code == 401


def test_verify_assertion_requires_exp(monkeypatch):
    private_key, jwks = make_key()
    monkeypatch.setattr(cf_access, "_fetch_jwks", lambda _settings: jwks)
    token = jwt.encode(
        {"aud": AUD, "iss": ISS, "email": "editor@example.com", "iat": int(time.time())},
        private_key,
        algorithm="RS256",
        headers={"kid": "kid-1"},
    )

    with pytest.raises(ApiError) as excinfo:
        cf_access.verify_assertion(token, make_settings())
    assert excinfo.value.status_code == 401


def test_verify_assertion_requires_iat(monkeypatch):
    private_key, jwks = make_key()
    monkeypatch.setattr(cf_access, "_fetch_jwks", lambda _settings: jwks)
    now = int(time.time())
    token = jwt.encode(
        {"aud": AUD, "iss": ISS, "email": "editor@example.com", "exp": now + 300},
        private_key,
        algorithm="RS256",
        headers={"kid": "kid-1"},
    )

    with pytest.raises(ApiError) as excinfo:
        cf_access.verify_assertion(token, make_settings())
    assert excinfo.value.status_code == 401


def test_verify_assertion_rejects_future_iat(monkeypatch):
    private_key, jwks = make_key()
    monkeypatch.setattr(cf_access, "_fetch_jwks", lambda _settings: jwks)

    with pytest.raises(ApiError) as excinfo:
        cf_access.verify_assertion(
            make_token(private_key, iat=int(time.time()) + 120), make_settings()
        )
    assert excinfo.value.status_code == 401


def test_load_jwks_returns_503_when_fetch_fails(monkeypatch):
    def fail(_settings):
        raise urllib.error.URLError("boom")

    monkeypatch.setattr(cf_access, "_fetch_jwks", fail)

    with pytest.raises(ApiError) as excinfo:
        cf_access.load_jwks(make_settings())
    assert excinfo.value.status_code == 503
    assert excinfo.value.code == "access_verification_unavailable"


def test_load_jwks_returns_503_on_invalid_jwks(monkeypatch):
    def invalid(_settings):
        raise jwt.PyJWKSetError("invalid jwks")

    monkeypatch.setattr(cf_access, "_fetch_jwks", invalid)

    with pytest.raises(ApiError) as excinfo:
        cf_access.load_jwks(make_settings())
    assert excinfo.value.status_code == 503


def test_load_jwks_uses_stale_cache_within_limit(monkeypatch):
    private_key, jwks = make_key()

    def fail(_settings):
        raise urllib.error.URLError("boom")

    monkeypatch.setattr(cf_access, "_fetch_jwks", fail)
    cf_access._jwks_cache[TEAM] = (time.monotonic() - 600, jwks)

    claims = cf_access.verify_assertion(make_token(private_key), make_settings())
    assert claims["email"] == "editor@example.com"


def test_load_jwks_rejects_cache_older_than_limit(monkeypatch):
    _, jwks = make_key()

    def fail(_settings):
        raise urllib.error.URLError("boom")

    monkeypatch.setattr(cf_access, "_fetch_jwks", fail)
    cf_access._jwks_cache[TEAM] = (time.monotonic() - cf_access.JWKS_STALE_MAX_SECONDS - 60, jwks)

    with pytest.raises(ApiError) as excinfo:
        cf_access.load_jwks(make_settings())
    assert excinfo.value.status_code == 503


def test_unknown_kid_forces_jwks_refetch(monkeypatch):
    private_key, jwks = make_key()
    calls = {"count": 0}

    def fetch(_settings):
        calls["count"] += 1
        return jwks

    monkeypatch.setattr(cf_access, "_fetch_jwks", fetch)

    with pytest.raises(ApiError):
        cf_access.verify_assertion(make_token(private_key, kid="unknown"), make_settings())
    assert calls["count"] == 2


def test_load_jwks_returns_503_on_http_error(monkeypatch):
    def fail(_settings):
        raise urllib.error.HTTPError("https://example.invalid", 404, "not found", {}, None)

    monkeypatch.setattr(cf_access, "_fetch_jwks", fail)

    with pytest.raises(ApiError) as excinfo:
        cf_access.load_jwks(make_settings())
    assert excinfo.value.status_code == 503


def test_load_jwks_returns_503_on_timeout(monkeypatch):
    def fail(_settings):
        raise TimeoutError("timeout")

    monkeypatch.setattr(cf_access, "_fetch_jwks", fail)

    with pytest.raises(ApiError) as excinfo:
        cf_access.load_jwks(make_settings())
    assert excinfo.value.status_code == 503


def test_load_jwks_returns_503_on_empty_keys(monkeypatch):
    monkeypatch.setattr(
        cf_access, "_fetch_jwks", lambda _settings: PyJWKSet.from_dict({"keys": []})
    )

    with pytest.raises(ApiError) as excinfo:
        cf_access.load_jwks(make_settings())
    assert excinfo.value.status_code == 503


class _FakeHttpResponse:
    def __init__(self, body: bytes) -> None:
        self._body = body

    def __enter__(self):
        return self

    def __exit__(self, *exc_info) -> bool:
        return False

    def read(self) -> bytes:
        return self._body


@pytest.mark.parametrize("payload", [b"null", b"[]", b'"string"', b"{not json"])
def test_load_jwks_returns_503_for_non_object_payload(monkeypatch, payload: bytes):
    """JWKS が JSON の null / 配列 / 文字列 / 不正 JSON でも 500 にせず 503 にする。

    ``_fetch_jwks`` を差し替えず、実際の HTTP 応答パース経路を通す。
    """
    monkeypatch.setattr(
        cf_access.urllib.request, "urlopen", lambda *_args, **_kwargs: _FakeHttpResponse(payload)
    )

    with pytest.raises(ApiError) as excinfo:
        cf_access.load_jwks(make_settings())
    assert excinfo.value.status_code == 503
    assert excinfo.value.code == "access_verification_unavailable"
