# Contributing to FastCulli

Thanks for wanting to help. This page explains how to get started, what we look for in a pull request, and how we review.

You're welcome here whether you write every line yourself or work with a coding assistant such as Claude Code, Codex or Cursor.

## Before you start

1. **Check what already exists.** Search the open issues and pull requests, and skim [`AGENTS.md`](AGENTS.md). Your problem may already be tracked or explained.
2. **Open an issue first for features and UX changes.** If you want to add a feature, change navigation or change how culling gestures work, open a feature request so we can agree on the scope before you spend time on it.
3. **Small fixes can go straight to a pull request.** Bug fixes with clear steps to reproduce, test improvements, accessibility fixes and documentation changes don't need an issue.
4. **Read [`AGENTS.md`](AGENTS.md) and [`CONTEXT.md`](CONTEXT.md).** They describe the architecture, the words we use for things, and the safety rules the code must never break.

## Working with AI tools

Pull requests written with AI help are welcome. A person still owns each one:

- **Explain the change.** You don't have to know every generated line by heart. The pull request does have to say clearly what it changes, why, and what it leaves alone. Keep it to one problem.
- **Say which tool you used.** Name the tool or model in the pull request template, and say what you checked yourself.
- **Run it.** Run the safety check and the tests (see below) on a simulator or a device before you open the pull request. Don't submit output you haven't run.
- **Stay for the review.** You answer the review comments. Very large or unfocused pull requests will be closed with a request to split them up.

## What gets reviewed first

| Priority | Area | Examples |
|---|---|---|
| **P0** | Data safety | Accidental deletes, Immich endpoint safety, Keychain and privacy, the PhotoKit delete confirmation |
| **P1** | Crashes, sync bugs and data loss | Preview decoding crashes, database migrations, stuck downloads or uploads, broken onboarding |
| **P2** | Speed, ergonomics and layout | Scrolling and latency, iPad and foldable layouts, VoiceOver and Dynamic Type, iCloud loading |
| **P3** | New features and polish | New ways to cull, new photo piles, visual details, new sync options |

## Setting up your fork

You need a Mac with Xcode 26 or newer (Swift 6, iOS 26 SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

### 1. Signing and bundle ID

Your signing settings live in `Config/Local.xcconfig`, which git ignores:

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Put your Apple Team ID in it and, if you install on a real device, a bundle ID of your own:

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
FASTCULLI_BUNDLE_ID = com.yourname.fastculli
```

Don't commit this file, and don't put your Team ID in `project.yml`.

### 2. Turn on the pre-commit hook

```bash
brew install gitleaks
./Scripts/install-hooks.sh
```

From then on, every commit is checked for secrets (API keys, tokens, passwords) with [gitleaks](https://github.com/gitleaks/gitleaks), and for forbidden Immich endpoints. If the hook finds something, the commit stops and tells you which line. CI runs the same secret scan on every push and pull request.

### 3. Generate the project and run the tests

```bash
xcodegen generate
./Scripts/check-forbidden-endpoints.sh

# Unit and engine tests
xcodebuild -scheme FastCulli \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:PureTests -only-testing:EngineTests \
  test
```

The tests run against a fake Immich server and a fake photo library, so you don't need a real server or your own photos. If you change UI, run `UISmokeTests` too.

To install on your own device, including with a free Apple account, see [`docs/install-on-device.md`](docs/install-on-device.md).

## Pull request checklist

- [ ] The pre-commit hook is on (`./Scripts/install-hooks.sh`) and passes: no secrets, no forbidden endpoints.
- [ ] `xcodegen generate` runs cleanly. If you added or moved files, `project.yml` is up to date and `FastCulli.xcodeproj` isn't committed.
- [ ] `PureTests` and `EngineTests` pass, and `UISmokeTests` too if you changed UI.
- [ ] No real Immich addresses, API keys, Apple Team IDs or personal photos in code, fixtures or screenshots.
- [ ] The description says what changed, why, and how you tested it.
