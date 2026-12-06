# Security Policy

## Reporting a Vulnerability

If you discover a security or data-safety issue in FastCulli (such as credential leakage, Keychain handling issues, or anything that could trigger unintended server mutations or photo deletions), please **do not** open a public issue.

Instead, report it privately via **GitHub Security Advisories** ("Report a vulnerability" under the Security tab of this repository), or contact the maintainer via [dacbreakpoint.com](https://www.dacbreakpoint.com).

Please include:
- A clear description of the issue and its potential impact.
- Steps to reproduce or the affected code paths.
- Suggested mitigations if you have them.

## Security & Safety Architecture

- **Non-destructive Immich client:** FastCulli is engineered to never call Immich delete, trash, archive, upload, original-download, or album endpoints. This invariant is enforced in CI via `./Scripts/check-forbidden-endpoints.sh` and runtime assertions in `FakeImmichServer`.
- **Local-only credential storage:** Optional Immich API keys are stored exclusively in the iOS Keychain on the user's device and are never logged or transmitted anywhere except to the user-configured Immich server.
- **Two-step Local deletion:** Apple Photos deletion staging never mutates the library during culling. Deletions only occur after explicit user review and iOS's native confirmation sheet, moving items into Apple Photos' Recently Deleted album (30-day recovery).
- **Zero telemetry:** FastCulli contains no analytics, crash-reporting SDKs, advertising frameworks, or third-party trackers.
