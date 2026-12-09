"""Minimal Aura API client that mimics the Android app's request headers."""

from __future__ import annotations

import json
import os
import time
import uuid
from pathlib import Path
from typing import Any

import requests

APP_VERSION = "4.7.4570"
DEVICE_FILE = Path(__file__).resolve().parent.parent / ".aura-test-device.json"
DEFAULT_BASE_URL = "https://api.pushd.com"


def current_user(login_body: Any) -> dict:
    """`result.current_user` from a login/register response, or {} if absent."""
    result = (login_body or {}).get("result") or {}
    return result.get("current_user") or {}


def _device_identity() -> dict[str, str]:
    """Stable per-checkout device IDs so repeated runs look like one client, not many."""
    if DEVICE_FILE.exists():
        return json.loads(DEVICE_FILE.read_text())
    identity = {
        "device_identifier": str(uuid.uuid4()),
        "client_device_id": str(uuid.uuid4()),
        "identifier_for_vendor": str(uuid.uuid4()),
    }
    DEVICE_FILE.write_text(json.dumps(identity, indent=2) + "\n")
    DEVICE_FILE.chmod(0o600)
    return identity


class AuraClient:
    def __init__(self, base_url: str | None = None, delay: float = 0.25) -> None:
        self.base_url = (base_url or os.environ.get("AURA_BASE_URL") or DEFAULT_BASE_URL).rstrip("/")
        self.delay = delay
        self.identity = _device_identity()
        self.token: str | None = None
        self.user_id: str | None = None
        self.session = requests.Session()
        self.session.headers.update({
            "User-Agent": f"Aura/{APP_VERSION} (Android 34; Client)",
            "Accept": "application/json",
            "Accept-Language": "en-US",
            "X-Device-Identifier": self.identity["device_identifier"],
            "X-Client-Device-Id": self.identity["client_device_id"],
        })

    # ---- auth ----

    def login_body(self, email: str, password: str) -> dict[str, Any]:
        return {
            "user": {"email": email, "password": password},
            "locale": "en-US",
            "app_identifier": "com.pushd.client",
            "identifier_for_vendor": self.identity["identifier_for_vendor"],
            "client_device_id": self.identity["client_device_id"],
        }

    def login(self, email: str, password: str) -> requests.Response:
        resp = self.request("POST", "/v5/login.json", json=self.login_body(email, password), auth=False)
        if resp.ok:
            user = current_user(resp.json())
            self.token = user.get("auth_token")
            self.user_id = user.get("id")
        return resp

    def use_token(self, token: str, user_id: str) -> None:
        self.token, self.user_id = token, user_id

    def auth_headers(self) -> dict[str, str]:
        if not self.token or not self.user_id:
            return {}
        return {"X-Token-Auth": self.token, "X-User-Id": self.user_id}

    # ---- transport ----

    def request(self, method: str, path: str, *, auth: bool = True, headers: dict | None = None, **kwargs: Any) -> requests.Response:
        merged = {"X-Request-Id": str(uuid.uuid4())}
        if auth:
            merged.update(self.auth_headers())
        merged.update(headers or {})
        kwargs.setdefault("timeout", 30)
        time.sleep(self.delay)
        return self.session.request(method, self.base_url + path, headers=merged, **kwargs)

    def get(self, path: str, **kwargs: Any) -> requests.Response:
        return self.request("GET", path, **kwargs)
