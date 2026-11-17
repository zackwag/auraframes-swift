# AGENTS.md

## Project overview

`auraframes-swift` is an unofficial Swift package for the Aura Frames API. It has two targets:

- `AuraFramesAPI`: generated at build time by `swift-openapi-generator` from `Sources/AuraFramesAPI/openapi.yaml`, configured by `openapi-generator-config.yaml`. Don't hand-edit generated code; it lives under `.build/plugins/outputs/`.
- `AuraFrames`: the public, hand-written layer. `AuraClient` (login, session), `AuraHeadersMiddleware` (the Android app's device and auth headers), `AuraDateTranscoder` (ISO 8601 with or without milliseconds), and `FrameAssetPages` (cursor pagination that skips empty filtered pages).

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

## Updating the spec

Copy the new `openapi.yaml` from the `aura-frames-openapi` project over `Sources/AuraFramesAPI/openapi.yaml`, then `swift build`. With `namingStrategy: idiomatic`, two JSON keys that map to the same camelCase name (for example `upload_priority` and `uploadPriority`) won't compile, so fix collisions in the spec, not here.

## Commit and PR conventions

- Commit messages and PR titles must follow [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `docs:`, `chore:`, `refactor:`, `test:`, `ci:`, `build:`, `perf:`, `style:`, `revert:`), optionally with a scope, e.g. `fix(pagination): stop on empty cursor`.
- This repo squash-merges pull requests only; the PR title becomes the final commit message on `main`.
- release-please manages versions and `CHANGELOG.md`; don't edit either by hand.
