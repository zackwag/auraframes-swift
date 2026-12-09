"""Opt-in write tests. Each one changes a single value, verifies it, and restores it.

Requires AURA_ALLOW_WRITES=1 and AURA_WRITE_FRAME_ID. If a restore fails, the test
fails with the original value so you can put it back by hand. That is the only
place this suite prints account data.
"""

from __future__ import annotations

import pytest

from conftest import MAX_PAGES, frame_asset_pages, observe, restore_failed, selected_state

pytestmark = [pytest.mark.live, pytest.mark.write]

MARKER = " (aura-openapi test)"


def _frame(api, frame_id: str) -> dict:
    return api.call("GET", "/v5/frames/{frame_id}.json", path_params={"frame_id": frame_id})["frame"]


def test_update_frame_name_roundtrip(write_frame_id, api):
    original = _frame(api, write_frame_id).get("name")
    if not original:
        pytest.skip("Frame has no name to round-trip")
    path = {"frame_id": write_frame_id}
    try:
        body = api.call("PUT", "/v5/frames/{frame_id}.json", path_params=path, json={"frame": {"name": original + MARKER}})
        assert body["frame"]["name"] == original + MARKER, "PUT response did not echo the new name"
        assert _frame(api, write_frame_id)["name"] == original + MARKER, "GET after PUT did not show the new name"
    finally:
        try:
            api.call("PUT", "/v5/frames/{frame_id}.json", path_params=path, json={"frame": {"name": original}})
            restored = _frame(api, write_frame_id)["name"]
            if restored != original:
                raise AssertionError("name differs after restore")
        except BaseException as exc:  # noqa: BLE001 - surface any restore problem
            restore_failed("frame name", original, exc)


def test_update_account_smart_suggestions_roundtrip(write_frame_id, api):
    def current() -> dict:
        return api.call("GET", "/v5/account/current")["result"]["current_user"]

    original = current().get("smart_suggestions_off")
    if original is None:
        pytest.skip("smart_suggestions_off is null; nothing safe to restore to")
    flipped = not original
    try:
        body = api.call("POST", "/v5/account/update", json={"user": {"smart_suggestions_off": flipped}})
        echoed = body["result"]["current_user"].get("smart_suggestions_off")
        observe("account_update_echoes_change", echoed == flipped)
        assert current()["smart_suggestions_off"] == flipped, "GET after update did not show the change"
    finally:
        try:
            api.call("POST", "/v5/account/update", json={"user": {"smart_suggestions_off": original}})
            if current()["smart_suggestions_off"] != original:
                raise AssertionError("value differs after restore")
        except BaseException as exc:  # noqa: BLE001
            restore_failed("account smart_suggestions_off", original, exc)


def test_exclude_then_select_asset_roundtrip(write_frame_id, api):
    """Hide one of your photos from the slideshow, then show it again.

    `exclude_asset` keeps the photo in the frame's set but stops it displaying;
    `select_asset` puts it back. Neither removes or re-uploads anything.
    """
    # Ask the server for only this user's slideshow photos (FrameAPI.assets `user_id` param).
    # It filters each page after fetching it, so leading pages can be empty but still carry
    # a cursor; keep paging until a page has photos.
    me = api.client.user_id
    assets, settings, empty_pages = [], {}, 0
    for page_assets, page_settings in frame_asset_pages(api, write_frame_id, "selected", user_id=me):
        if page_assets:
            assets, settings = page_assets, page_settings
            break
        empty_pages += 1
    observe("user_id_filter_empty_pages_before_results", empty_pages)
    observe("user_id_filter_honored", all(a.get("user_id") == me for a in assets))
    assert all(a.get("user_id") == me for a in assets), "user_id filter returned other users' photos"
    candidates = [a["id"] for a in assets if (settings.get(a.get("id")) or {}).get("selected") is True]
    if not candidates:
        pytest.skip(f"No slideshow photos uploaded by you on this frame within {MAX_PAGES} pages")
    asset_id = candidates[0]
    path = {"frame_id": write_frame_id}
    body = {"assets": [{"asset_id": asset_id}]}
    try:
        api.call("POST", "/v5/frames/{frame_id}/exclude_asset", path_params=path, json=body)
        after = selected_state(api, write_frame_id, asset_id)
        observe("exclude_asset_selected_after", after)
        assert after is not True, "asset still selected after exclude_asset"
    finally:
        try:
            api.call("POST", "/v5/frames/{frame_id}/select_asset", path_params=path, json=body)
            restored = selected_state(api, write_frame_id, asset_id)
            observe("select_asset_selected_after", restored)
            if restored is False:
                raise AssertionError("asset not selected after select_asset")
        except BaseException as exc:  # noqa: BLE001
            restore_failed("frame asset selection", asset_id, exc)
