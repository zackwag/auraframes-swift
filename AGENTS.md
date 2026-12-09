# AGENTS.md

## Project overview

`auraframes-swift` is an unofficial Swift package for the Aura Frames API. It has two targets:

- `AuraFramesAPI`: generated at build time by `swift-openapi-generator` from `Sources/AuraFramesAPI/openapi.yaml`, configured by `openapi-generator-config.yaml`. Don't hand-edit generated code; it lives under `.build/plugins/outputs/`.
- `AuraFrames`: the public, hand-written layer. `AuraClient` (login, session), `AuraHeadersMiddleware` (the Android app's device and auth headers), `AuraDateTranscoder` (ISO 8601 with or without milliseconds), `FrameAssetPages` (cursor pagination that skips empty filtered pages), and `uploadPhoto` in `Upload.swift` (Cognito credentials, a SigV4-signed S3 `PUT`, then `batchUpdateAssets`). Cognito and S3 calls go through the client's `ClientTransport`, so `MockTransport` covers them too.

## Setup

Requires Swift 6.0+ (Xcode 16+). Dependencies come from SwiftPM: swift-openapi-generator, swift-openapi-runtime, swift-openapi-urlsession and swift-http-types.

## Build / Test

```bash
swift build
swift test
```

Tests use Swift Testing and a `MockTransport`; they never call the real API.

## Lint / Format

```bash
swiftlint
```

Configured via `.swiftlint.yml`. CI runs it with `--strict`.

## Live smoke tests

`Tests/AuraFramesTests/LiveSmokeTests.swift` calls the real API read-only and runs only when `AURA_EMAIL` and `AURA_PASSWORD` are set (`AURA_FRAME_ID` optionally pins the frame). CI never sets them. `LiveUploadTests.swift` writes to the account and also needs `AURA_ALLOW_UPLOAD=1` and `AURA_FRAME_ID`. Failures go through `call(_:_:ok:)`/`describe(_:)`, which report operation, status and decoding path only: `ClientError`'s own description includes request headers (the auth token), so don't print errors directly in that file, and evaluate comparisons into booleans before `#expect`.

## Updating the spec

Never hand-edit `Sources/AuraFramesAPI/openapi.yaml`. Edit the source spec, `openapi/openapi.yaml`, then regenerate the copy:

```bash
scripts/sync-spec.rb
swift build
```

The script rewrites `anyOf: [{$ref}, {type: 'null'}]` to a plain `$ref`, because swift-openapi-generator silently drops properties using that form. After building, check the generator emitted no `Schema "null" is not supported ... skipping` warnings. With `namingStrategy: idiomatic`, two JSON keys that map to the same camelCase name (for example `upload_priority` and `uploadPriority`) won't compile, so fix collisions in the source spec.

The source spec keeps `anyOf` with `null` because the server sends explicit nulls and the contract tests in `openapi/tests` validate real responses against it. See `openapi/README.md` for running them; the live ones need an Aura account.

## Commit and PR conventions

- Commit messages and PR titles must follow [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `docs:`, `chore:`, `refactor:`, `test:`, `ci:`, `build:`, `perf:`, `style:`, `revert:`), optionally with a scope, e.g. `fix(pagination): stop on empty cursor`.
- This repo squash-merges pull requests only; the PR title becomes the final commit message on `main`.
- release-please manages versions and `CHANGELOG.md`; don't edit either by hand.
