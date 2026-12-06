# FastCulli

See [`AGENTS.md`](AGENTS.md) for the hard safety rules, the layout, conventions, and verification commands.

See [`CONTEXT.md`](CONTEXT.md) for domain terminology.

## Quick Commands

```bash
xcodegen generate
./Scripts/check-forbidden-endpoints.sh
xcodebuild -scheme FastCulli -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:PureTests -only-testing:EngineTests test
```
