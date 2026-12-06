# AGENTS.md — FastCulli

This is the engineering guide for AI coding agents and human contributors working on **FastCulli**, a native SwiftUI iPhone & iPad app for fast, calm photo culling across **Apple Photos (local)** and optional self-hosted **Immich (v3.2+)** servers.

Read this file and `CONTEXT.md` before changing code.

## Hard Rules (Never Violate)

1. **Immich is strictly non-destructive.** The app must NEVER call any Immich delete, trash, archive, upload, original-download, or album endpoint. There is no such code path in `App/` or `Engine/`. Verify with `./Scripts/check-forbidden-endpoints.sh`.
2. **Immich favourite safety.** Never send `isFavorite: false` for an asset without an explicit local `notFavourite` `Verdict`, and never mix `true` and `false` in a single bulk update call.
3. **Local deletion is always two-step and reversible.** In Local Apple Photos mode, culling only stages deletions (`LocalDeleteReviewView`). Deletions never hit `PHPhotoLibrary` until the user explicitly confirms in Delete Review, and even then go through iOS's single-batch confirmation into Apple Photos' Recently Deleted (30-day recovery).
4. **No secrets or personal data in the repo.** Never commit real server URLs, API keys, Apple Team IDs (`Config/Local.xcconfig` is gitignored), pulled SQLite databases, or real personal photos.
5. **Test through the seams.** Every engine behaviour is tested against either:
   - `FakeImmichServer` (in-process `URLProtocol`) + real GRDB in-memory/temp database + temp files, or
   - `FakeLocalPhotoLibrary` + real GRDB in-memory database.

## Layout

Only the top-level split is written down here; for anything finer, read the folders themselves.

- `Engine/`: pure Swift, no SwiftUI. Models, the culling reducer, PhotoKit and Immich access, GRDB persistence, sync, and the test fakes (`FakeImmichServer`, `FakeLocalPhotoLibrary`) under `Engine/TestSupport/`.
- `App/`: the SwiftUI app. One folder per area (Onboarding, Local, Home, Grid, Cull, Settings, ...).
- `Tests/`: `PureTests` (no I/O), `EngineTests` (real GRDB with the fakes), `UITests` (XCUITest smoke suites), `Fixtures` (synthetic Immich JSON).
- `Config/`: build settings. `Config/Local.xcconfig` (gitignored) holds your own signing.
- `Scripts/`: the endpoint safety check, git hook install, app icon rendering, simulator screenshots.
- `docs/`: install guide, README screenshots, app icon SVG sources.

## Stack & Conventions

- **Swift 6 strict concurrency**, SwiftUI, iOS/iPadOS 17+, universal target (iPhone, iPad, resizable/foldable layouts).
- **GRDB** for SQLite persistence; **ImageIO** downsampling for fast decode; **XcodeGen** (`project.yml`) for generating `FastCulli.xcodeproj`.
- **Never commit `FastCulli.xcodeproj` edits directly** — update `project.yml` and regenerate with `xcodegen generate`.
- **Bundle IDs & identifiers are dynamic** (`$(FASTCULLI_BUNDLE_ID)` in `Config/Base.xcconfig`, derived via `Bundle.main.bundleIdentifier` in code for Keychain, Reachability, and `BGTaskScheduler` identifiers). Never hardcode bundle IDs or Apple Team IDs.
- **UI Accessibility Identifiers**: Place identifiers on leaf `Text` / `Button` controls (avoid stamping `.accessibilityIdentifier` onto `ContentUnavailableView` or wrapper stacks that override child identifiers). The existing identifiers are in the views themselves (`grep -rn accessibilityIdentifier App`) and the UI tests that use them.

## Build & Verification Commands

```bash
# 1. Regenerate Xcode project from project.yml
xcodegen generate

# 2. Safety invariant check (must always pass)
./Scripts/check-forbidden-endpoints.sh

# 3. Fast unit + engine tests (no UI simulator launch overhead)
xcodebuild -scheme FastCulli \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:PureTests -only-testing:EngineTests \
  test

# 4. UI smoke tests
xcodebuild -scheme FastCulli \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:UISmokeTests \
  test

# 5. Universal iPad build check
xcodebuild -scheme FastCulli \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' \
  build
```

> Tip: Replace `iPhone 17 Pro` / `iPad Pro 13-inch (M5)` with any available simulator from `xcrun simctl list devices available`.

## Visual Inspection

Use `./Scripts/simshot.sh` to build, boot a simulator in deterministic synthetic UI-test mode, and capture a PNG into `.derived/simshot/`:

```bash
./Scripts/simshot.sh -o .derived/simshot/home.png
./Scripts/simshot.sh -d "iPad Pro 13-inch (M5)" -o .derived/simshot/ipad.png
```
