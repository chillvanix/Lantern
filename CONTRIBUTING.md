# Contributing to Lantern

Thanks for taking a look. Bug reports, ideas and pull requests are all welcome.

## Reporting a problem

Open an [issue](https://github.com/chillvanix/Lantern/issues) with what you did, what you expected
and what happened. The Lantern version (Lantern › About), your macOS and Xcode versions, and
whether the app runs in a Simulator or on a device help a lot. For a security problem, use
[a private report](https://github.com/chillvanix/Lantern/security/advisories/new) instead.

## Getting set up

You need macOS 15 or later, a current Xcode, and two tools:

```bash
brew install xcodegen swiftlint
cd Apps && xcodegen generate && open Lantern.xcodeproj
```

Run `LanternDemo` in a Simulator and `LanternMac` on your Mac; `-demo` as a launch argument gives the
Mac app a built-in demo device. [docs/architecture.md](docs/architecture.md) explains how the parts
fit together.

## Making a change

1. Branch from `main` and keep the change focused: one fix or feature per pull request.
2. Add or update tests. New tests use Swift Testing (`@Test`, `#expect`).
3. Check everything CI checks:

   ```bash
   .claude/skills/verify/verify.sh          # SwiftLint, tests, and all three app builds
   .claude/skills/verify/verify.sh --quick  # lint and tests only
   ```

4. Open a pull request against `main`. It's merged once CI passes; `main` takes changes only
   through pull requests.

**Changing the wire protocol** (anything in `Sources/LanternKit` that travels between the app and
the Mac): update [docs/protocol](docs/protocol/README.md) and re-record the golden fixtures with
`LANTERN_RECORD_FIXTURES=1 swift test --filter ProtocolFixture`, then read that diff. A change an
older peer can't decode also bumps `LanternService.protocolVersion`.

## Style

Swift 6 with strict concurrency, SwiftLint as configured in `.swiftlint.yml`, and the project's
file header on every source file. Prefer code a reviewer understands on first reading over clever
code, and comments that say *why*.

## Working with Claude Code

The repository comes with its AI setup: [CLAUDE.md](CLAUDE.md), skills in `.claude/skills`
(`/verify`, `/pr-review`, `/ui-check`) and hooks in `.claude/hooks` that lint and test before a
commit and keep pushes off `main`. You don't need Claude Code to contribute; if you use it, these
load on their own.

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).
