# Lantern

Lantern lets a developer inspect a running iOS or macOS app from a Mac: user defaults, network
traffic (with response mocks), logs, files, SQLite databases and push notifications. An SDK
inside the app talks to the Mac app over a small wire protocol (length-prefixed frames, one JSON
message each). A Simulator app's databases are the exception: the Mac reads them from the app's
container on its own disk.

The repository is public and used by other people. Readability matters more than cleverness:
write code and prose that a reviewer understands on first reading.

## Map

| Path | What |
|---|---|
| `Sources/LanternKit` | Wire protocol and transport, shared by both sides, plus the read-only `SQLiteReader` both sides use. The SDK depends on it; the Mac app compiles the same sources as its own framework target. Guidance in `.claude/rules/protocol.md`. |
| `Sources/Lantern` | The SDK: runtime, plugins (defaults, network, logs, files, database, push), `URLProtocol` interception, log capture. |
| `Inject` | `libLanternInject.dylib`, the SDK for apps built without it. Its sources are **symlinks** into `Sources/`; edit the originals. |
| `Sources/LanternHost` | Mac-model logic worth testing without the app: mock rules (`MockStore`), requests to the app and their replies, and where databases are read from (`DatabaseSources`: a Simulator container on disk, else the app). |
| `Sources/LanternMCP` | The MCP server: tools, JSON-RPC, the Unix-socket transport. It sees the app through the `LanternInspector` / `InspectedSession` protocols. Guidance in `.claude/rules/mcp.md`. |
| `Sources/lantern-mcp` | The stdio bridge that MCP clients start; it ships inside `Lantern.app` and forwards to the running app. |
| `Apps/Mac` | The Mac app (SwiftUI, Observation). Guidance in `.claude/rules/mac-app.md`. |
| `Apps/Demo`, `Apps/DemoNoSDK` | *Brew*, the iOS demo app, with and without the SDK. |
| `Apps/project.yml` | XcodeGen spec for the apps. The `.xcodeproj` is generated; don't edit it. |
| `Tests/` | `LanternKitTests` (protocol, transport), `LanternTests` (SDK), `LanternHostTests` and `LanternMCPTests`. The Mac app's logic that needs tests belongs in a package target; `Apps/MacUITests` only drives its UI (not in CI, see Commands). |
| `Scripts/` | `build-inject.sh`, `release.sh`. |

## Documentation

Read the one that fits the task before starting it. They're linked rather than imported, so they
cost no context until needed.

| File | Read it when |
|---|---|
| [README.md](README.md) | Changing anything a user sees or sets up; it stays short and links to `docs/` for detail. |
| [docs/architecture.md](docs/architecture.md) | Before changing how the parts fit: architecture, repository map, design notes (actors on Network.framework queues, `URLProtocol` details, mocks). |
| [docs/sdk.md](docs/sdk.md) | Touching the SDK's API or what it supports; *Known limitations* lists trade-offs made on purpose. |
| [docs/simulator.md](docs/simulator.md), [docs/mocking.md](docs/mocking.md), [docs/security.md](docs/security.md) | Changing SDK-free injection, response mocks, or anything that affects who can reach the app. |
| [docs/protocol/](docs/protocol/README.md) | Touching the wire protocol. Start at the index, then read only the topic at hand: |
| ↳ [channels/](docs/protocol/channels) | A plugin's messages: one file per channel (`app`, `defaults`, `network`, `logs`, `files`, `database`, `push`). |
| ↳ [handshake.md](docs/protocol/handshake.md) | The hello, `app.incompatible`, and when `protocolVersion` changes. |
| ↳ [framing.md](docs/protocol/framing.md), [encoding.md](docs/protocol/encoding.md) | Bytes on the wire: frames, JSON rules, `PlistValue`. |
| ↳ [discovery.md](docs/protocol/discovery.md), [security.md](docs/protocol/security.md), [limits.md](docs/protocol/limits.md) | Finding apps (loopback, usbmuxd), who may connect, every size and timeout. |
| [docs/mcp.md](docs/mcp.md) | Touching MCP tools: the tool contract (names, arguments, result shapes) every host implements. |
| [Tests/Fixtures/protocol/README.md](Tests/Fixtures/protocol/README.md) | Adding or re-recording protocol fixtures, or testing another implementation against them. |
| [RELEASING.md](RELEASING.md) | Preparing a release: signing, notarization, the release workflow, the Homebrew cask. |
| [.swiftlint.yml](.swiftlint.yml) | A lint rule seems wrong; the file says why rules are on or off. |

## Commands

```sh
swift build                                   # every package target: SDK, LanternKit, LanternHost, LanternMCP, lantern-mcp
swift test --parallel                         # all package tests
swiftlint lint --strict                       # what CI runs

cd Apps && xcodegen generate                  # after adding or removing app files
xcodebuild -project Apps/Lantern.xcodeproj -scheme LanternMac -destination 'platform=macOS' build
xcodebuild -project Apps/Lantern.xcodeproj -scheme LanternDemo -destination 'generic/platform=iOS Simulator' build
xcodebuild -project Apps/Lantern.xcodeproj -scheme LanternDemoNoSDK -destination 'generic/platform=iOS Simulator' build
```

`LANTERN_RECORD_FIXTURES=1 swift test --filter ProtocolFixture` re-records the protocol's golden
fixtures after a deliberate wire change; review that diff line by line.

`-demo` as a launch argument starts the Mac app with a built-in demo device, useful for UI work
without a Simulator. `-isolated` goes further: only the demo device, no discovery, no MCP socket,
mock rules kept in memory, so it runs beside a Lantern in use; `-isolatedAppearance light|dark`
picks its appearance.

UI tests (`Apps/MacUITests`, not in CI) need this Mac's Automation Mode, enabled once with
`sudo automationmodetool enable-automationmode-without-authentication`. They build the app as
`dev.lantern.mac.isolated`, because XCUITest quits any running app with the bundle ID it tests:

```sh
xcodebuild -project Apps/Lantern.xcodeproj -scheme LanternMac -destination 'platform=macOS' \
  LANTERN_BUNDLE_ID_SUFFIX=.isolated test
```

`ScreenshotUITests` keeps a screenshot of every tool, light and dark, in the result bundle:
`xcrun xcresulttool export attachments --path <result>.xcresult --output-path <folder>`.

## How we work

- `main` holds only finished, deliverable work: a release can be cut from it at any moment.
  A PR into `main` is opened only when its task is complete. Work that takes several steps
  (a redesign, a new platform) stays on its feature branch, without a PR, and goes into `main`
  as one PR once the whole of it is done.
- Every change goes on a feature branch. Small, focused commits whose subject says what
  changed for the user or the code ("Defaults editor: …", "SDK: …").
- Before saying a change is done, run `/verify` (everything CI runs). For UI changes, look at
  the result in the running app, not only at the code; `/ui-check` prepares it for a person.
- `/pr-review` reviews a PR the way this project expects; `/release` publishes a version.
- Hooks in `.claude/hooks` enforce the hard rules (git, lint, the build); when one blocks a
  command, its message says why and what to do instead.
- Prefer moving logic down into `LanternKit`, the SDK or (for the Mac app's models)
  `LanternHost`, where `swift test` covers it, over adding it to SwiftUI views.
- Keep the SDK harmless to the app it runs in: debug builds only, nothing that changes the app's
  behaviour, bounded memory, no work on the main thread that can be avoided.
- Comments explain *why*, not what. Doc comments on public API. Every source file starts with the
  project's file header (SwiftLint checks it).
- Changes that affect users get a line in the README when they change how Lantern is used.

## Style

- Swift 6 with strict concurrency. The package uses explicit isolation; the apps use default
  `MainActor` isolation (`SWIFT_DEFAULT_ACTOR_ISOLATION`).
- Swift Testing (`@Test`, `#expect`) for new tests.
- Lines up to 160 characters. `.swiftlint.yml` has the rest.
