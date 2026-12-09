"""Opt-in photo upload tests: S3 -> batch_update -> select_asset -> remove_asset, and upload -> delete.

Requires AURA_ALLOW_WRITES=1, AURA_WRITE_FRAME_ID and AURA_ALLOW_UPLOAD=1.

Side effects of the select round-trip, cleaned up where the API allows:

- A synthetic gradient JPEG is uploaded to S3 with public read, as the app does. It stays there unless
  deleting the asset also removes it.
- One asset record is created on your account. It stays, but it is taken off the frame.
- Selecting it on the frame may post an "added a photo" activity and push to the frame's members.
  The test deletes that activity if it finds one; a push already sent can't be recalled.

The delete tests never select the asset on a frame, so they notify nobody. They record whether the
asset record and the S3 object are gone afterwards.
"""

from __future__ import annotations

import base64
import hashlib
import os
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path

import pytest
import requests

from conftest import observe, restore_failed, selected_state
from s3_upload import S3_HOST, UploadError, bucket_for, cognito_credentials, put_object

pytestmark = [pytest.mark.live, pytest.mark.write, pytest.mark.upload]

FIXTURE = Path(__file__).resolve().parent / "fixtures" / "test-photo.jpg"
WIDTH, HEIGHT = 1600, 1200


def _now() -> str:
    """`PushdModel.formatDateForJSON`: `yyyy-MM-dd'T'HH:mm:ss.SSS'Z'`."""
    now = datetime.now(timezone.utc)
    return now.strftime("%Y-%m-%dT%H:%M:%S.") + f"{now.microsecond // 1000:03d}Z"


def _upload_asset(api, *, original_file_name: str = "aura-openapi-test.jpg") -> tuple[str, str, str]:
    """Upload the fixture and register it. Returns (asset_id, local_identifier, S3 key)."""
    # Random bytes after the JPEG end marker keep the MD5 unique per run, so the server can't dedupe.
    data = FIXTURE.read_bytes() + os.urandom(16)
    content_md5 = base64.b64encode(hashlib.md5(data).digest()).decode()
    key = f"{uuid.uuid4()}.jpg"
    try:
        put_object(bucket_for(api.client.base_url), key, data, cognito_credentials(), content_md5=content_md5)
    except UploadError as exc:
        pytest.fail(str(exc), pytrace=False)
    observe("s3_put_ok", True)

    local_id = f"aura-openapi-test-{uuid.uuid4()}"
    now = _now()
    body = api.call("PUT", "/v5/assets/batch_update.json", json={"assets": [{
        "local_identifier": local_id,
        "file_name": key,
        "md5_hash": content_md5,
        "original_file_name": original_file_name,
        "width": WIDTH,
        "height": HEIGHT,
        "taken_at": now,
        "modified_at": now,
        "selected": True,
        "favorite": False,
        "orientation": 1,
        "region_of_interest": None,
        "upload_priority": 0,
        "is_b2": False,
        "is_video_b2": False,
    }]})
    observe("batch_update_response_keys", sorted(body or {}))
    successes = (body or {}).get("successes") or []
    asset_id = next((s.get("id") for s in successes if s.get("local_identifier") == local_id), None)
    if not asset_id:
        pytest.fail("batch_update returned no `successes` entry for the uploaded local_identifier", pytrace=False)
    return asset_id, local_id, key


def _activity_for(api, frame_id: str, asset_id: str) -> str | None:
    body = api.call(
        "GET",
        "/v5/frames/{frame_id}/activities.json",
        path_params={"frame_id": frame_id},
        params={"eligible_promo": "2022-12-14", "limit": 10},
        validate=False,
    )
    for activity in body.get("activities") or []:
        if asset_id in (activity.get("representative_asset_ids") or []):
            return activity.get("id")
    return None


POLL_SECONDS, POLL_INTERVAL = 30, 3


def _wait_for(check, seconds: float = POLL_SECONDS) -> tuple[object, float]:
    """Call `check` until it returns a truthy value or time runs out. Returns (last value, seconds waited)."""
    start = time.monotonic()
    while True:
        value = check()
        waited = time.monotonic() - start
        if value or waited >= seconds:
            return value, round(waited, 1)
        time.sleep(POLL_INTERVAL)


def _has_image_urls(api, asset_id: str) -> bool:
    asset = api.call("GET", "/v5/assets/{asset_id}.json", path_params={"asset_id": asset_id}, validate=False)["asset"]
    return bool(asset.get("thumbnail_url") or asset.get("landscape_url") or asset.get("portrait_url"))


def test_upload_select_remove_roundtrip(write_frame_id, api):
    if os.environ.get("AURA_ALLOW_UPLOAD") != "1":
        pytest.skip("Upload test is opt-in: set AURA_ALLOW_UPLOAD=1 as well (see module docstring)")

    asset_id, local_id, _ = _upload_asset(api)
    asset = api.call("GET", "/v5/assets/{asset_id}.json", path_params={"asset_id": asset_id})["asset"]
    observe("uploaded_asset_local_identifier_matches", asset.get("local_identifier") == local_id)
    observe("uploaded_asset_user_is_me", asset.get("user_id") == api.client.user_id)

    found = api.call("POST", "/v5/assets/assets_for_local_identifiers.json", json={"local_identifiers": [local_id]})
    observe("upload_lookup_many_matched", len(found.get("assets") or []))
    one = api.call("GET", "/v5/assets/asset_for_local_identifier.json", params={"local_identifier": local_id}, ok=(200, 404))
    observe("upload_lookup_one_found", one is not None)

    processed, waited = _wait_for(lambda: _has_image_urls(api, asset_id))
    observe("upload_processed_before_select", processed)
    observe("upload_processing_seconds", waited)

    path = {"frame_id": write_frame_id}
    # The app sends the owner with the ID (`ClientAPI.a0`); `asset_id` alone returned 200 and did nothing.
    assets = {"assets": [{"asset_id": asset_id, "user_id": api.client.user_id}]}
    activity_id = None
    try:
        selected = api.call("POST", "/v5/frames/{frame_id}/select_asset", path_params=path, json=assets)
        observe("select_asset_response_keys", sorted(selected or {}))
        observe("select_asset_number_failed", (selected or {}).get("number_failed"))
        state, waited = _wait_for(lambda: selected_state(api, write_frame_id, asset_id))
        observe("upload_selected_state", state)
        observe("upload_select_seconds", waited)
        assert state is True, "uploaded asset not selected on the frame after select_asset"
        activity_id = _activity_for(api, write_frame_id, asset_id)
        observe("upload_created_activity", activity_id is not None)
    finally:
        try:
            removed = api.call("POST", "/v5/frames/{frame_id}/remove_asset", path_params=path, json=assets)
            observe("remove_asset_response_keys", sorted(removed or {}))
            observe("remove_asset_number_failed", (removed or {}).get("number_failed"))
            after = selected_state(api, write_frame_id, asset_id)
            observe("remove_asset_state_after", after)
            if after is True:
                raise AssertionError("asset still selected after remove_asset")
            activity_id = activity_id or _activity_for(api, write_frame_id, asset_id)
            if activity_id:
                api.call("DELETE", "/v5/activities/{activity_id}", path_params={"activity_id": activity_id})
                observe("upload_activity_deleted", _activity_for(api, write_frame_id, asset_id) is None)
        except BaseException as exc:  # noqa: BLE001
            restore_failed("uploaded test asset on the frame (remove it in the app)", asset_id, exc)


def _s3_status(api, key: str) -> int:
    """Anonymous GET of the uploaded object: 200 while it's publicly readable, 403/404 once it's gone."""
    url = f"https://{S3_HOST}/{bucket_for(api.client.base_url)}/{key}"
    return requests.get(url, timeout=30).status_code


def _asset_status(api, asset_id: str) -> int:
    resp = api.client.request("GET", f"/v5/assets/{asset_id}.json")
    return resp.status_code


@pytest.mark.parametrize("how", ["delete", "destroy_by_local_identifier"])
def test_upload_then_delete(write_frame_id, api, how):
    """Uploads without selecting it on a frame (so nobody is notified), deletes it, and checks what's left."""
    if os.environ.get("AURA_ALLOW_UPLOAD") != "1":
        pytest.skip("Upload test is opt-in: set AURA_ALLOW_UPLOAD=1 as well (see module docstring)")

    asset_id, local_id, key = _upload_asset(api, original_file_name=f"aura-openapi-delete-test-{how}.jpg")
    observe(f"{how}_s3_status_before", _s3_status(api, key))
    if how == "delete":
        body = api.call("DELETE", "/v5/assets/{asset_id}.json", path_params={"asset_id": asset_id}, ok=(200, 204))
    else:
        body = api.call("POST", "/v5/assets/destroy_by_local_identifier.json", json={"local_identifier": local_id}, ok=(200, 204))
    observe(f"{how}_response_keys", sorted(body or {}))

    asset_gone, waited = _wait_for(lambda: _asset_status(api, asset_id) != 200)
    observe(f"{how}_asset_gone", asset_gone)
    observe(f"{how}_asset_status_after", _asset_status(api, asset_id))
    observe(f"{how}_asset_gone_seconds", waited)
    found = api.call("POST", "/v5/assets/assets_for_local_identifiers.json", json={"local_identifiers": [local_id]})
    observe(f"{how}_lookup_by_local_identifier_after", len(found.get("assets") or []))
    gone, waited = _wait_for(lambda: _s3_status(api, key) != 200)
    observe(f"{how}_s3_status_after", _s3_status(api, key))
    observe(f"{how}_s3_gone_seconds", waited if gone else None)
    if not asset_gone:
        restore_failed("test asset that survived the delete (delete it in the app)", asset_id, AssertionError(how))
