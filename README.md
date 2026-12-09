# auraframes-swift

Unofficial Swift client for the Aura Frames API (`api.pushd.com`). Not affiliated with or endorsed by Aura.

The client is generated at build time from [`openapi.yaml`](Sources/AuraFramesAPI/openapi.yaml), an OpenAPI 3.1 description recovered from the Aura Android app and checked against the live API. A small hand-written layer adds what the spec can't express: logging in, the app's device and auth headers, and pagination.

## Requirements

- Swift 6.0+
- macOS 14+ or iOS 17+

## Installation

```swift
.package(url: "https://github.com/zackwag/auraframes-swift", branch: "main"),
```

```swift
.product(name: "AuraFrames", package: "auraframes-swift"),
```

## Usage

```swift
import AuraFrames

// Persist the identity and session between launches. Reusing the identity keeps the account
// from seeing a new device on every run, and device-scoped lookups keep working.
let client = AuraClient(identity: .random())
let session = try await client.login(email: email, password: password)

// Every operation in the spec is on `client.api`.
let frames = try await client.api.listFrames().ok.body.json.frames ?? []

// Pages follow `next_page_cursor` and skip the empty pages the server returns when filtering by user.
for try await page in client.frameAssets(frameId: frameId, filter: .selected, userId: session.userId) {
    for asset in page.assets ?? [] {
        print(asset.value1.id ?? "")
    }
}
```

Upload a photo and put it on a frame. `uploadPhoto` does what the app does: an S3 `PUT` with credentials from Aura's Cognito identity pool, then `batchUpdateAssets`. Send the owner's `user_id` with the asset ID when selecting, or the call returns `200` and does nothing:

```swift
let assetId = try await client.uploadPhoto(jpeg, localIdentifier: "my-photo-1", width: 4032, height: 3024)
_ = try await client.api.selectFrameAssets(
    path: .init(frameId: frameId),
    body: .json(.init(assets: [.case1(.init(assetId: assetId, userId: session.userId))]))
)
```

Later launches can skip the login call:

```swift
let client = AuraClient(identity: savedIdentity, session: savedSession)
```

`login` throws `AuraError.wrongCredentials` for a wrong email or password (the server answers `475`).

## Things the API does that you might not expect

- Unauthenticated requests get `400`, not `401`.
- `removeFrameAssets` only takes an asset off a frame. `deleteAsset` (or `destroyAssetByLocalIdentifier`) deletes it from the account, and its S3 object stops being publicly readable within a second.
- `select_asset` is applied asynchronously: a just-uploaded photo shows up as selected a few seconds after the `200`.
- `Asset.location` is `[longitude, latitude]`.
- Photos uploaded through the app are stored in S3 with public read access. `uploadPhoto` does the same.

## Development

```bash
swift build
swift test
```

The unit tests use a mock transport. A read-only live suite runs too when credentials are set, and skips otherwise:

```bash
read -rs "AURA_PASSWORD?Aura password: " && export AURA_PASSWORD
AURA_EMAIL=you@example.com swift test
```

It logs in, then decodes the current user, frames, one frame, frame assets (with and without the `user_id` filter), one asset, the activity feed, notifications (without marking them viewed), sources and member asset counts. Failures report the operation, HTTP status and decoding path, never tokens or response values.

An opt-in upload test uploads a small generated JPEG, puts it on the frame you name, then takes it off. The JPEG stays in S3 and the asset record stays on the account, and selecting it may notify the frame's members:

```bash
AURA_ALLOW_UPLOAD=1 AURA_FRAME_ID=<frame id> AURA_EMAIL=you@example.com swift test
```

The source spec lives in [`openapi/`](openapi), along with Python contract tests that check it against the live API. `Sources/AuraFramesAPI/openapi.yaml` is generated from it by `scripts/sync-spec.rb`, which adapts nullable references for the generator; edit the source spec and re-run the script rather than editing the copy.

`Package.resolved` pins `swift-collections` to 1.6.0. Release 1.7 doesn't compile on the Swift 6.4 beta toolchain: it expects a standard-library `Iterable` protocol the beta lacks. The pin only affects this checkout; packages that depend on this one resolve their own versions.

## License

MIT
