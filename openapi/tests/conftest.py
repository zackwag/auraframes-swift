"""Shared fixtures for the live Aura API contract tests.

Credentials come only from the environment:

- `AURA_EMAIL` and `AURA_PASSWORD`, or
- `AURA_TOKEN` and `AURA_USER_ID` (skip the login call)

Optional: `AURA_BASE_URL`, `AURA_FRAME_ID` (pin which frame is exercised).
"""

from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Any

import pytest

from aura_client import AuraClient, current_user
from spec import Spec

REPORT_DIR = Path(__file__).resolve().parent.parent / "reports"

_COVERAGE: dict[str, list[str]] = {}
_DRIFT: dict[str, dict[str, str]] = {}
_OBSERVATIONS: dict[str, Any] = {}


def observe(key: str, value: Any) -> None:
    """Record a fact about live behavior that isn't a pass/fail assertion."""
    _OBSERVATIONS[key] = value


def pytest_sessionfinish(session: pytest.Session, exitstatus: int) -> None:
    if not _COVERAGE and not _DRIFT and not _OBSERVATIONS:
        return
    REPORT_DIR.mkdir(exist_ok=True)
    all_ops = sorted(Spec().operation_ids())
    report = {
        "exercised": dict(sorted(_COVERAGE.items())),
        "not_exercised": [op for op in all_ops if op not in _COVERAGE],
        "undocumented_fields": {op: dict(sorted(f.items())) for op, f in sorted(_DRIFT.items()) if f},
        "observations": dict(sorted(_OBSERVATIONS.items())),
    }
    (REPORT_DIR / "contract-report.json").write_text(json.dumps(report, indent=2) + "\n")


@pytest.fixture(scope="session")
def spec() -> Spec:
    return Spec()


@pytest.fixture(scope="session")
def credentials() -> dict[str, str]:
    email, password = os.environ.get("AURA_EMAIL"), os.environ.get("AURA_PASSWORD")
    token, user_id = os.environ.get("AURA_TOKEN"), os.environ.get("AURA_USER_ID")
    if email and password:
        return {"email": email, "password": password}
    if token and user_id:
        return {"token": token, "user_id": user_id}
    pytest.skip("Set AURA_EMAIL/AURA_PASSWORD or AURA_TOKEN/AURA_USER_ID to run live tests")


@pytest.fixture(scope="session")
def login_response(credentials: dict[str, str]) -> Any:
    """Raw login response, or None when a token was supplied instead."""
    if "token" in credentials:
        return None
    client = AuraClient()
    resp = client.login(credentials["email"], credentials["password"])
    return resp


@pytest.fixture(scope="session")
def client(credentials: dict[str, str], login_response: Any) -> AuraClient:
    c = AuraClient()
    if login_response is None:
        c.use_token(credentials["token"], credentials["user_id"])
        return c
    if not login_response.ok:
        pytest.fail(f"Login failed with HTTP {login_response.status_code}", pytrace=False)
    user = current_user(login_response.json())
    if not user.get("auth_token") or not user.get("id"):
        pytest.fail("Login succeeded but `result.current_user.auth_token` / `.id` were missing", pytrace=False)
    c.use_token(user["auth_token"], user["id"])
    return c


class Api:
    """Call an operation, assert status, validate against the spec, and record drift."""

    def __init__(self, client: AuraClient, spec: Spec) -> None:
        self.client, self.spec = client, spec

    def call(
        self,
        method: str,
        template: str,
        *,
        path_params: dict[str, str] | None = None,
        params: dict[str, Any] | None = None,
        ok: tuple[int, ...] = (200,),
        auth: bool = True,
        validate: bool = True,
        json: Any = None,
    ) -> Any:
        op = self.spec.operation(template, method.lower())
        op_id = op["operationId"]
        url = template.format(**(path_params or {}))
        resp = self.client.request(method, url, params=params, auth=auth, json=json)
        _cover(op_id, resp.status_code)
        if resp.status_code not in ok:
            pytest.fail(f"{op_id}: HTTP {resp.status_code}, expected {ok}{_server_message(resp)}", pytrace=False)
        if resp.status_code != 200 or not resp.content:
            return None
        body = resp.json()
        pointer = self.spec.response_schema_pointer(template, method.lower())
        if pointer is None or not validate:
            return body
        _DRIFT.setdefault(op_id, {}).update(self.spec.undocumented(body, pointer))
        errors = self.spec.errors(body, pointer)
        if errors:
            pytest.fail(f"{op_id}: response does not match spec\n  " + "\n  ".join(errors), pytrace=False)
        return body


def _cover(op_id: str, status: int) -> None:
    """Keep every distinct status seen per operation (e.g. login: 200 and 475)."""
    seen = _COVERAGE.setdefault(op_id, [])
    if str(status) not in seen:
        seen.append(str(status))


def record(op_id: str, status: int, spec: Spec, body: Any = None, pointer: str | None = None) -> None:
    """Record coverage/drift for calls made outside `Api.call` (login, auth probes)."""
    _cover(op_id, status)
    if body is not None and pointer:
        _DRIFT.setdefault(op_id, {}).update(spec.undocumented(body, pointer))


def _server_message(resp: Any) -> str:
    try:
        message = resp.json().get("message")
    except ValueError:
        return ""
    return f" (server message: {str(message)[:200]})" if message else ""


@pytest.fixture(scope="session")
def api(client: AuraClient, spec: Spec) -> Api:
    return Api(client, spec)


FRAMES_PARAMS = {"include_recent_assets": "true", "include_shared_albums": "true"}
FRAME_ASSETS_PARAMS = {"limit": 5, "count": "true"}


# Data fixtures fetch without validating so one schema mismatch doesn't error every
# dependent test; the matching test in test_read_only.py does the validation.
@pytest.fixture(scope="session")
def frames(api: Api) -> list[dict]:
    body = api.call("GET", "/v5/frames.json", params=FRAMES_PARAMS, validate=False)
    return body.get("frames", [])


@pytest.fixture(scope="session")
def frame_id(frames: list[dict]) -> str:
    pinned = os.environ.get("AURA_FRAME_ID")
    if pinned:
        return pinned
    physical = [f for f in frames if f.get("frame_type") in (None, "")]
    chosen = (physical or frames or [None])[0]
    if not chosen:
        pytest.skip("Account has no frames")
    return chosen["id"]


@pytest.fixture(scope="session")
def frame_assets(api: Api, frame_id: str) -> dict:
    return api.call(
        "GET",
        "/v5/frames/{frame_id}/assets.json",
        path_params={"frame_id": frame_id},
        params=FRAME_ASSETS_PARAMS,
        validate=False,
    )


@pytest.fixture(scope="session")
def write_frame_id() -> str:
    """Frame for round-trip write tests. Both opt-ins are required; nothing is auto-selected."""
    if os.environ.get("AURA_ALLOW_WRITES") != "1":
        pytest.skip("Write tests are opt-in: set AURA_ALLOW_WRITES=1 and AURA_WRITE_FRAME_ID")
    frame_id = os.environ.get("AURA_WRITE_FRAME_ID")
    if not frame_id:
        pytest.skip("Set AURA_WRITE_FRAME_ID to the frame the write tests may modify")
    return frame_id


def restore_failed(what: str, original: object, exc: BaseException) -> None:
    """Fail with what to put back by hand. The only place the write suites print account data."""
    pytest.fail(
        f"RESTORE FAILED for {what}: {exc}. Put it back manually; original value was {original!r}",
        pytrace=False,
    )


PAGE_SIZE = 50
MAX_PAGES = 20  # up to 1,000 photos scanned; all reads


def frame_asset_pages(api: Api, frame_id: str, filter_value: str, user_id: str | None = None):
    """Yield (assets, settings_by_asset_id) per page, following next_page_cursor.

    With `user_id` the server filters each page after fetching it, so leading pages can be
    empty while still carrying a cursor.
    """
    cursor = None
    for _ in range(MAX_PAGES):
        params: dict[str, Any] = {"filter": filter_value, "limit": PAGE_SIZE}
        if user_id:
            params["user_id"] = user_id
        if cursor:
            params["cursor"] = cursor
        body = api.call(
            "GET",
            "/v5/frames/{frame_id}/assets.json",
            path_params={"frame_id": frame_id},
            params=params,
            validate=False,
        )
        settings = {s.get("asset_id"): s for s in body.get("asset_settings") or []}
        yield body.get("assets") or [], settings
        cursor = body.get("next_page_cursor")
        if not cursor:
            return


def selected_state(api: Api, frame_id: str, asset_id: str) -> bool | None:
    """`selected` for one of your assets on the frame, or None if it isn't on the frame at all."""
    for _, settings in frame_asset_pages(api, frame_id, "all", user_id=api.client.user_id):
        if asset_id in settings:
            return settings[asset_id].get("selected")
    return None


@pytest.fixture(scope="session")
def asset_id(frame_assets: dict) -> str:
    assets = frame_assets.get("assets") or []
    if not assets:
        pytest.skip("Frame has no assets")
    return assets[0]["id"]
