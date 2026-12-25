<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Lantern icon">
</p>

<h1 align="center">Lantern</h1>

<p align="center">
  <b>Look inside your running iOS app from your Mac.</b><br>
  Network traffic, response mocks, user defaults, logs, files, SQLite databases and push notifications — live and editable.<br>
  Any app in the Simulator with zero code changes; on an iPhone with two lines of setup.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/iOS-18%2B-blue" alt="iOS 18+">
  <img src="https://img.shields.io/badge/macOS-15%2B-blue" alt="macOS 15+">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT">
</p>

<!-- The window: a Debug build started with `-isolated -isolatedAppearance dark` (demo device only),
     captured with `screencapture -o -l <window id>`. The mock rules: `-snapshot readme-mocks`, rendered
     offscreen from the demo device. -->
<p align="center">
  <img src="docs/images/window.png" width="900" alt="Lantern showing a running app's network requests, with its tools in the sidebar">
</p>

## What it does

| | |
|---|---|
| **Network** | Every `URLSession` request, including sessions the app builds itself: status, timing, headers, JSON, images, **copy as cURL**. |
| **Mocks** | Answer a request with your own response, like Charles's Map Local. No proxy, no certificates. |
| **Defaults** | Every `UserDefaults` key with its real type, live; edit, add and delete. App Groups included. |
| **Logs** | `os.Logger`, `NSLog`, `print()` and `Lantern.log(…)` in one console. |
| **Push** | Send a notification to a Simulator app without a backend, through the real delivery path. |
| **Files** | Browse the sandbox and App Groups, preview, save to your Mac, delete. |
| **Database** | Core Data, SwiftData and SQLite tables, live as the app writes, and read-only SQL queries against them. |
| **Agents** | An MCP server, so Claude Code and other agents can do all of the above. |

Sessions survive disconnects, so after a crash the requests and logs leading up to it stay readable.
Every tool in detail: [docs/features.md](docs/features.md).

## Install

```bash
brew install --cask chillvanix/tap/lantern
```

Or download the notarized DMG from [Releases](https://github.com/chillvanix/Lantern/releases). Lantern
lives outside the Mac App Store because it talks to `usbmuxd` and runs `simctl`, which the App Store
sandbox doesn't allow.

Once a day Lantern asks GitHub for its latest release and says so at the foot of the sidebar when
there's a newer one. Installed with Homebrew, **Update** quits Lantern, runs `brew upgrade` and opens
it again. Turn the check off under *Lantern → Check for Updates Automatically*.

## Quick start

**In a Simulator, no code changes.** Apps running in a Simulator show in Lantern's sidebar under
**In Simulator**: click **Inspect**. Or click the Simulator button at the top left of the toolbar
(⇧⌘L), pick any installed app and **Relaunch with Lantern**. Any app you can run in a Simulator
works, debug or release build ([how](docs/simulator.md)).

**On an iPhone, add the SDK.** Add the package and pick the **Lantern** product (no dependencies):

```swift
.package(url: "https://github.com/chillvanix/Lantern", from: "0.6.1")
```

Start it as early as possible, in debug builds only:

```swift
#if DEBUG
import Lantern
#endif

@main
struct MyApp: App {
    init() {
        #if DEBUG
        Lantern.start()
        #endif
    }
    // ...
}
```

No Info.plist keys, no permission prompts. Connect the iPhone by cable and it appears in Lantern.
Alamofire, configuration and the full list of what's supported: [docs/sdk.md](docs/sdk.md).

No app at hand? **Explore the Demo App** in Lantern runs an in-memory device.

## Mock a response

How does checkout look when the server returns 503? You don't need the backend to fail for real:

1. In **Network**, right-click the request › **Mock This Response…**
2. Set the status to 503 (or change headers, the body, add a delay).
3. Make the request again in the app. It gets the mocked response through its normal networking
   code; the row is marked **MOCK**.

<p align="center">
  <img src="docs/images/mocks.png" width="720" alt="Response mock rules in Lantern">
</p>

Every rule is listed under **Mocks** in the sidebar. Rules match URLs with `*`, belong to the app and survive relaunches, and work with or without the
SDK. Details: [docs/mocking.md](docs/mocking.md).

## For AI agents

Lantern is an [MCP](https://modelcontextprotocol.io) server. An agent can find the failing request
and read its body, check a default, query the app's database, search the logs around a crash, mock a
503 and watch how the app copes, or send a push:

```bash
claude mcp add --scope user lantern -- /Applications/Lantern.app/Contents/MacOS/lantern-mcp
```

**Help › Copy MCP Setup Command for Claude Code** copies the line with your app's path. Lantern
must be open; agents reach it over a Unix socket only your user can open, never a network port.
Other clients and the 28 tools: [docs/mcp.md](docs/mcp.md).

## Safe to leave wired up

- **Nothing on the network can reach it.** The SDK listens on `127.0.0.1` only; a device is
  reached through the same cable tunnel Xcode uses. No Wi-Fi, no Bonjour, no permission prompts.
- **It won't ship.** `Lantern.start()` does nothing in App Store builds, Xcode Previews and test
  hosts.
- **Nothing before a handshake**, and mocks live only while Lantern is connected.

The full picture, threat model included: [docs/security.md](docs/security.md).

## Documentation

| | |
|---|---|
| [Features](docs/features.md) | What each tool shows and can change |
| [Without the SDK](docs/simulator.md) | How Lantern gets into any Simulator app; keeping Xcode's debugger |
| [The SDK](docs/sdk.md) | Setup, Alamofire and other stacks, configuration, known limitations |
| [Mocking](docs/mocking.md) | URL patterns, rule order, scope, what can be mocked |
| [MCP](docs/mcp.md) | Agent setup and the tool catalog |
| [Security](docs/security.md) | Why it's safe to keep in debug builds |
| [How it works](docs/architecture.md) | Architecture, repository map, design notes |
| [Wire protocol](docs/protocol/README.md) | The app ↔ Mac protocol, specified for any language |

## Development

```bash
swift test                        # protocol, transport, SDK, Mac model, MCP
cd Apps && xcodegen generate      # Lantern.xcodeproj: LanternMac, LanternDemo, LanternDemoNoSDK
open Lantern.xcodeproj
```

Run `LanternDemo` in a Simulator and `LanternMac` on your Mac (`-demo` gives it sample data).
`LanternDemoNoSDK` is the same demo without the package, for trying **Relaunch with Lantern**.
Contributions are welcome: [CONTRIBUTING.md](CONTRIBUTING.md).

**Built with Claude Code.** The repository carries its AI setup:
[CLAUDE.md](CLAUDE.md) for orientation, skills for the repeatable work (`/verify` runs what CI
runs, `/pr-review`, `/ui-check`, `/release`), and hooks that enforce the hard rules: no push to
`main`, lint before every commit, golden protocol fixtures that must still match.
See [`.claude/`](.claude). Releases: [RELEASING.md](RELEASING.md).

## Roadmap

- Push to physical devices through APNs (token from the SDK, your `.p8` key in the Mac's keychain)
- A log of pushes the app received, with one-click resend
- Keychain inspector
- Breakpoints and response rewrites (edit a real response on its way to the app)

## License

MIT — see [LICENSE](LICENSE). The Mac app bundles the [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono) font,
under the SIL Open Font License 1.1 ([its license](Apps/Mac/Resources/Fonts/JetBrainsMono-OFL.txt)).
