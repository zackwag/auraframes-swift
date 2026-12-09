# Aura Frames OpenAPI

Unofficial OpenAPI 3.1 description of the Aura (Pushd) cloud API, recovered by static analysis of the Android app `com.pushd.client` 4.7.4570. See the `info.description` in `openapi.yaml` for provenance and caveats.

## Contract tests

The suite checks the spec against the live API using your own account. It's read-only apart from logging in: every other call is a `GET`, except `assets_for_local_identifiers`, which is a `POST` lookup that changes nothing. Notifications are listed without `mark_as_viewed`, so your inbox stays unread.

```bash
python3 -m venv .venv
.venv/bin/pip install -r requirements-test.txt
```

Offline checks on the spec (no network, no credentials):

```bash
.venv/bin/pytest -m "not live"
```

Live run. Read the password without echoing it or saving it to shell history:

```bash
read -rs "AURA_PASSWORD?Aura password: " && export AURA_PASSWORD
AURA_EMAIL=you@example.com .venv/bin/pytest
```

Or with 1Password, assuming an item named `Aura`:

```bash
AURA_EMAIL=you@example.com AURA_PASSWORD="op://Private/Aura/password" op run -- .venv/bin/pytest
```

Optional environment variables:

- `AURA_TOKEN` and `AURA_USER_ID`: reuse an existing session instead of logging in.
- `AURA_FRAME_ID`: pin which frame the frame-scoped tests use (defaults to the first physical frame).
- `AURA_BASE_URL`: point at `https://staging-api.pushd.com` instead of production.

### Write round-trips (opt-in)

`tests/test_write_roundtrip.py` changes one value at a time, verifies it, and restores it in a `finally` block: the frame name, the account's `smart_suggestions_off`, and exclude/re-select of one photo you uploaded to the frame. Both variables are required, and the frame is never chosen automatically:

```bash
AURA_ALLOW_WRITES=1 AURA_WRITE_FRAME_ID=<frame uuid> AURA_EMAIL=you@example.com .venv/bin/pytest -m write
```

The frame ID is the `id` of a frame from `GET /v5/frames.json`. If a restore fails, the test fails with the original value so you can fix it by hand. Without the two variables these tests skip.

### Photo upload round-trip (opt-in)

`tests/test_upload_roundtrip.py` uploads `tests/fixtures/test-photo.jpg` (a synthetic gradient) the way the app does: an unauthenticated Cognito identity, a SigV4 `PUT` to S3, then `batch_update`, `select_asset` on the write frame, and `remove_asset` in a `finally` block. It needs a third opt-in on top of the two above:

```bash
AURA_ALLOW_WRITES=1 AURA_ALLOW_UPLOAD=1 AURA_WRITE_FRAME_ID=<frame uuid> AURA_EMAIL=you@example.com .venv/bin/pytest -m upload
```

What it leaves behind:

- The JPEG stays in S3 with public read, the same ACL the app puts on every photo.
- The asset record stays on your account, off the frame.
- Selecting the photo may post an "added a photo" activity and push a notification to the frame's members. The test deletes the activity if it finds it, but a push that's already been sent can't be recalled. Use a frame where you're the only member if you have one.

`test_upload_then_delete` uploads twice more and deletes each upload, once with `DELETE /v5/assets/{id}.json` and once with `destroy_by_local_identifier.json`. Neither endpoint is in the Android app; both come from third-party clients of the iOS app. These uploads are never put on a frame, so nobody is notified. The report records whether the asset record and the S3 object are gone afterwards. Run only these with `-k delete`.

## What a run produces

- Test failures list schema mismatches as JSON paths, the failing keyword and the observed JSON type. Response values are never printed.
- `reports/contract-report.json` lists exercised and unexercised operations, response keys the server sent that the spec doesn't declare (key path and JSON type only), and auth observations.

The report contains no personal data, but `reports/` and `.aura-test-device.json` are gitignored anyway. The device file holds random IDs that make repeated runs look like one client.
