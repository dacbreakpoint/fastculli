## Intent & Summary
<!-- Clearly explain WHAT this PR changes and WHY it is needed. Focus on user impact and scope. -->

- **What:**
- **Why:**
- **Related issue:** Fixes #

## AI Assistance Disclosure
<!-- AI-assisted PRs are welcome! Please note which tools helped and what you verified directly. -->
- [ ] No AI tools used
- [ ] AI-assisted (tool/model: `...`)

## Verification
<!-- Explain how you tested this change (simulator/device, unit tests, screenshots if UI changed). -->
- [ ] `./Scripts/check-forbidden-endpoints.sh` passed
- [ ] `PureTests` and `EngineTests` passed
- [ ] `UISmokeTests` passed (required for UI / navigation changes)
- [ ] Tested on iPhone and/or iPad simulator or device

## Safety & Scope Checklist
- [ ] Focused on one clear problem / intent
- [ ] No Immich delete, trash, archive, upload, or album endpoints added
- [ ] No real server URLs, API keys, Apple Team IDs, or personal photos included
- [ ] If files/settings changed, updated `project.yml` rather than committing `FastCulli.xcodeproj`
