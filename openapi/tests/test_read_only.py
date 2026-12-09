"""Read-only GET endpoints, validated against the spec. Nothing here changes account state."""

from __future__ import annotations

import pytest

from conftest import FRAME_ASSETS_PARAMS, FRAMES_PARAMS, observe

pytestmark = pytest.mark.live


def test_get_current_user(api):
    body = api.call("GET", "/v5/account/current")
    assert body["result"]["current_user"]["id"] == api.client.user_id


def test_list_frames(api):
    body = api.call("GET", "/v5/frames.json", params=FRAMES_PARAMS)
    assert isinstance(body["frames"], list)


def test_get_frame(api, frame_id):
    body = api.call("GET", "/v5/frames/{frame_id}.json", path_params={"frame_id": frame_id})
    assert body["frame"]["id"] == frame_id


def test_get_frame_assets(api, frame_id):
    body = api.call(
        "GET",
        "/v5/frames/{frame_id}/assets.json",
        path_params={"frame_id": frame_id},
        params=FRAME_ASSETS_PARAMS,
    )
    assert "assets" in body


@pytest.mark.parametrize("filter_value", ["all", "selected", "unselected"])
def test_get_frame_assets_filter(api, frame_id, filter_value):
    api.call(
        "GET",
        "/v5/frames/{frame_id}/assets.json",
        path_params={"frame_id": frame_id},
        params={"filter": filter_value, "limit": 1},
    )


def test_frame_assets_pagination(api, frame_id, frame_assets):
    cursor = frame_assets.get("next_page_cursor")
    if not cursor:
        pytest.skip("First page had no next_page_cursor")
    api.call(
        "GET",
        "/v5/frames/{frame_id}/assets.json",
        path_params={"frame_id": frame_id},
        params={"limit": 5, "cursor": cursor},
    )


def test_get_frame_member_asset_counts(api, frame_id):
    api.call("GET", "/v5/frames/{frame_id}/asset_counts.json", path_params={"frame_id": frame_id})


def test_get_frame_invite_suggestions(api, frame_id):
    api.call("GET", "/v5/frames/{frame_id}/invite_suggestions.json", path_params={"frame_id": frame_id})


def test_get_frame_smart_albums(api, frame_id):
    api.call("GET", "/v5/frames/{frame_id}/smart_albums", path_params={"frame_id": frame_id})


def test_get_ambient_device(api, frame_id):
    """404 is acceptable: most frames have no Google Photos Ambient link."""
    api.call(
        "GET",
        "/v5/frames/{frame_id}/google_photos_ambient_device",
        path_params={"frame_id": frame_id},
        ok=(200, 404),
    )


def test_get_asset(api, asset_id):
    body = api.call("GET", "/v5/assets/{asset_id}.json", path_params={"asset_id": asset_id})
    assert body["asset"]["id"] == asset_id


def test_get_applicable_frames_for_asset(api, asset_id):
    api.call("GET", "/v5/attachments/applicable_frames_for_asset.json", params={"asset_id": asset_id})


def test_get_playlist_assets(api, frame_id, playlists):
    body = api.call("GET", "/v5/frames/{frame_id}/smart_albums", path_params={"frame_id": frame_id})
    candidates = ((body or {}).get("playlists") or []) + playlists
    playlist_id = _first_id(candidates)
    if not playlist_id:
        pytest.skip("No playlists to page")
    api.call(
        "GET",
        "/v5/playlists/{playlist_id}/assets.json",
        path_params={"playlist_id": playlist_id},
        params={"frame_id": frame_id, "limit": 5},
    )


def test_is_smart_album_generation_scheduled(api):
    api.call("GET", "/v5/albums/is_smart_album_generation_scheduled")


def test_get_network_birthdays(api):
    api.call("GET", "/v5/network_birthdays.json")


def test_get_notification_settings(api):
    api.call("GET", "/v5/notifications/settings")


def test_list_sources(api):
    api.call("GET", "/v5/sources.json")


# ---------- legacy ClientAPI endpoints ----------


def _first_id(items: list[dict] | None) -> str | None:
    return next((i["id"] for i in items or [] if i.get("id")), None)


ACTIVITIES_PARAMS = {"eligible_promo": "2022-12-14", "limit": 10}
# What the app sends. `mark_as_viewed` is deliberately left out: it changes notification state.
NOTIFICATIONS_PARAMS = {"exclude_frame": "true", "exclude_activity": "true"}


@pytest.fixture(scope="module")
def frame_activities(api, frame_id) -> dict:
    return api.call(
        "GET",
        "/v5/frames/{frame_id}/activities.json",
        path_params={"frame_id": frame_id},
        params=ACTIVITIES_PARAMS,
        validate=False,
    )


@pytest.fixture(scope="module")
def notifications(api) -> list[dict]:
    body = api.call("GET", "/v5/notifications.json", params=NOTIFICATIONS_PARAMS, validate=False)
    return body.get("notifications") or []


@pytest.fixture(scope="module")
def playlists(api) -> list[dict]:
    body = api.call("GET", "/v5/playlists.json", validate=False)
    return body.get("playlists") or []


def test_list_frame_activities(api, frame_id):
    body = api.call(
        "GET",
        "/v5/frames/{frame_id}/activities.json",
        path_params={"frame_id": frame_id},
        params=ACTIVITIES_PARAMS,
    )
    assert isinstance(body["activities"], list)


def test_frame_activities_pagination(api, frame_id, frame_activities):
    cursor = frame_activities.get("next_page_cursor")
    if not cursor:
        pytest.skip("First activity page had no next_page_cursor")
    api.call(
        "GET",
        "/v5/frames/{frame_id}/activities.json",
        path_params={"frame_id": frame_id},
        params={**ACTIVITIES_PARAMS, "cursor": cursor},
    )


def test_list_activity_comments(api, frame_activities):
    activities = frame_activities.get("activities") or []
    commented = [a for a in activities if (a.get("comment_count") or 0) > 0]
    activity_id = _first_id(commented or activities)
    if not activity_id:
        pytest.skip("Frame has no activities")
    observe("activity_comments_on_commented_activity", bool(commented))
    body = api.call("GET", "/v5/activities/{activity_id}/comments.json", path_params={"activity_id": activity_id})
    assert isinstance(body["comments"], list)


def test_get_activity_assets(api, frame_activities):
    activity_id = _first_id(frame_activities.get("activities"))
    if not activity_id:
        pytest.skip("Frame has no activities")
    api.call(
        "GET",
        "/v5/activities/{activity_id}/assets.json",
        path_params={"activity_id": activity_id},
        params={"limit": 5},
    )


def test_list_notifications(api):
    body = api.call("GET", "/v5/notifications.json", params=NOTIFICATIONS_PARAMS)
    assert isinstance(body["notifications"], list)


def test_get_unviewed_notification_counts(api):
    body = api.call("GET", "/v5/notifications/num_unviewed.json")
    assert isinstance(body["inbox_badge_count"], int)


def test_get_notification_assets(api, notifications):
    candidates = [n for n in notifications if n.get("id")]
    if not candidates:
        pytest.skip("Inbox is empty")
    notification = next((n for n in candidates if n.get("frame_id")), candidates[0])
    params = {"frame_id": notification["frame_id"]} if notification.get("frame_id") else None
    api.call(
        "GET",
        "/v5/notifications/{notification_id}/assets.json",
        path_params={"notification_id": notification["id"]},
        params=params,
    )


def test_list_playlists(api):
    body = api.call("GET", "/v5/playlists.json")
    assert isinstance(body["playlists"], list)


def test_list_blocked_playlists(api):
    api.call("GET", "/v5/playlists/blocked.json")


@pytest.mark.parametrize("template", ["/v5/playlists/details.json", "/v5/playlists/excluded.json"])
def test_playlist_details_and_excluded(api, playlists, template):
    playlist_id = _first_id(playlists)
    if not playlist_id:
        pytest.skip("Account has no playlists")
    api.call("GET", template, params={"id": playlist_id})


def test_list_source_assets(api):
    sources = (api.call("GET", "/v5/sources.json", validate=False) or {}).get("sources") or []
    source_id = _first_id(sources)
    if not source_id:
        pytest.skip("Account has no photo sources")
    api.call("GET", "/v5/sources/{source_id}/assets.json", path_params={"source_id": source_id})


def test_get_frame_registration_status(api, frame_id, frames):
    frame = next((f for f in frames if f.get("id") == frame_id), {})
    if not frame.get("hw_serial"):
        pytest.skip("Frame has no hw_serial")
    api.call(
        "GET",
        "/v5/frames/{frame_id}/registration_gift_and_rma_status.json",
        path_params={"frame_id": frame_id},
        params={"hw_serial": frame["hw_serial"]},
    )


def test_assets_for_local_identifiers(api, frame_id):
    """POST, but a pure lookup: lists your uploaded assets by the client-side ID they were uploaded with."""
    body = api.call(
        "GET",
        "/v5/frames/{frame_id}/assets.json",
        path_params={"frame_id": frame_id},
        params={"limit": 50},
        validate=False,
    )
    mine = [a for a in body.get("assets") or [] if a.get("user_id") == api.client.user_id and a.get("local_identifier")]
    observe("own_assets_with_local_identifier_on_first_page", len(mine))
    if not mine:
        pytest.skip("No assets with a local_identifier uploaded by you on the first page")
    identifiers = [a["local_identifier"] for a in mine[:5]]
    found = api.call("POST", "/v5/assets/assets_for_local_identifiers.json", json={"local_identifiers": identifiers})
    observe("assets_for_local_identifiers_matched", len(found.get("assets") or []))
    # Lookups appear scoped to the uploading device, so photos from your phone 404 here.
    one = api.call(
        "GET",
        "/v5/assets/asset_for_local_identifier.json",
        params={"local_identifier": identifiers[0]},
        ok=(200, 404),
    )
    observe("asset_for_local_identifier_found", one is not None)
    if one is not None:
        assert (one.get("asset") or {}).get("local_identifier") == identifiers[0], "lookup returned a different asset"


def _point(value: object) -> tuple[float, float] | None:
    if isinstance(value, list) and len(value) == 2 and all(isinstance(v, (int, float)) for v in value):
        return value[0], value[1]
    return None


def test_asset_location_order(api, frame_id):
    """Record which index of `Asset.location` behaves like longitude. Counts only; no coordinates are kept."""
    body = api.call(
        "GET",
        "/v5/frames/{frame_id}/assets.json",
        path_params={"frame_id": frame_id},
        params={"limit": 50},
        validate=False,
    )
    points = [p for a in body.get("assets") or [] if (p := _point(a.get("location")))]
    if not points:
        pytest.skip("No located assets on the first page")
    observe("location_points", len(points))
    observe("location_index0_abs_over_90", sum(abs(p[0]) > 90 for p in points))
    observe("location_index1_abs_over_90", sum(abs(p[1]) > 90 for p in points))
