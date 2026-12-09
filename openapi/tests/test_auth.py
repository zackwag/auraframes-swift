"""Authentication contract: login shape and how the API accepts credentials."""

from __future__ import annotations

import pytest

from aura_client import AuraClient, current_user
from conftest import observe, record

pytestmark = pytest.mark.live


def test_login_response_matches_spec(login_response, spec):
    if login_response is None:
        pytest.skip("Token supplied via AURA_TOKEN; login not exercised")
    assert login_response.status_code == 200, f"HTTP {login_response.status_code}"
    body = login_response.json()
    pointer = spec.response_schema_pointer("/v5/login.json", "post")
    record("login", login_response.status_code, spec, body, pointer)
    errors = spec.errors(body, pointer)
    assert not errors, "login response does not match spec\n  " + "\n  ".join(errors)
    user = current_user(body)
    assert user.get("auth_token"), "result.current_user.auth_token missing"
    assert user.get("id"), "result.current_user.id missing"


def test_bad_password_is_rejected(credentials, spec):
    if "email" not in credentials:
        pytest.skip("Needs AURA_EMAIL to probe a failed login")
    resp = AuraClient().login(credentials["email"], "definitely-not-the-password-" + "x" * 8)
    record("login", resp.status_code, spec)
    assert resp.status_code in (400, 401, 403, 422, 475), f"unexpected HTTP {resp.status_code}"


def test_current_user_requires_auth(client):
    """Observed live: the API answers 400 (not 401/403) when auth headers are missing."""
    resp = client.get("/v5/account/current", auth=False)
    observe("unauthenticated_status", resp.status_code)
    assert resp.status_code in (400, 401, 403), f"unauthenticated request returned HTTP {resp.status_code}"


def test_token_without_user_id_header(client):
    """The app always sends both headers; record whether X-User-Id is actually required."""
    resp = client.get("/v5/account/current", auth=False, headers={"X-Token-Auth": client.token})
    observe("x_token_auth_only_status", resp.status_code)


def test_legacy_auth_token_query_param(client):
    """The legacy client sends `?auth_token=` *and* the auth headers. Record whether the query param works alone."""
    alone = client.get("/v5/account/current.json", auth=False, params={"auth_token": client.token})
    observe("query_param_only_status", alone.status_code)
    both = client.get("/v5/account/current.json", params={"auth_token": client.token})
    observe("query_param_plus_headers_status", both.status_code)
    assert both.status_code == 200, f"legacy path with headers + auth_token returned HTTP {both.status_code}"
