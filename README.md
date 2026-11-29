<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Lantern icon">
</p>

<h1 align="center">Lantern</h1>

<p align="center">
  <b>Look inside your running iOS app from your Mac.</b><br>
  User defaults, network traffic, logs and the sandbox file system — live, editable.<br>
  In the Simulator with zero code changes; on an iPhone with two lines of setup.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/iOS-18%2B-blue" alt="iOS 18+">
  <img src="https://img.shields.io/badge/macOS-15%2B-blue" alt="macOS 15+">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT">
</p>

---

Lantern has two parts:

- **The Mac app** — finds every inspectable app in a Simulator or on a device connected by cable, and shows what's inside. In a Simulator it can inspect **any app as it is**: pick it, and Lantern relaunches it with the inspector inside.
- **The SDK** — a small Swift package for your app's debug builds, needed on a physical device. It listens on the device's loopback interface and answers questions about the app.

<!-- Screenshots: run the Mac app with the `-demo` launch argument for the sample data. -->
<p align="center">
  <img src="docs/images/overview.png" width="900" alt="Overview">
</p>

## Features

| | |
|---|---|
| **Defaults** | Every key in `UserDefaults` with its real type (`Bool` vs `Int` vs `Double` stay distinct). Updates live as the app writes. Edit, add or delete values; booleans toggle right in the table. App Group suites (widgets, extensions) are found from the app's entitlements. |
| **Network** | Every `URLSession` request — including sessions the app builds itself. Status, timing, size, headers, pretty-printed and coloured JSON, image previews, one-click **copy as cURL**. |
| **Logs** | One console for `Lantern.log(...)`, the app's `os.Logger` / `NSLog` output, and everything printed to stdout/stderr — `print()`, swift-log, Kermit in KMP apps. Filter by level, category, source; follow mode. |
| **Push** | Send push notifications to a Simulator app without a backend: a payload editor with templates (alert, deep link, silent, actions, rich, time-sensitive, threads), size and `aps` validation, and the real delivery path via `simctl push` — banner, `willPresent`, `didReceive`, even launching a terminated app on tap. See what's in the app's Notification Center and its permission state. Physical devices (via APNs) are on the roadmap. |
| **Files** | Browse the sandbox and App Group containers, preview JSON / images / property lists / text / hex, save files to your Mac, delete them. On a Simulator, reveal the container in Finder. |
| **Overview** | App, device and connection at a glance, with counters that jump to the right tool. |

Sessions survive disconnects, so after a crash the logs and requests leading up to it stay readable. When you relaunch from Xcode, Lantern follows you to the new session.

## Install the Mac app

```bash
brew install --cask chillvanix/tap/lantern
```

Or download the notarized DMG from [Releases](https://github.com/chillvanix/Lantern/releases). Lantern is distributed outside the Mac App Store because it talks to `usbmuxd` and runs `simctl`, which the App Store sandbox doesn't allow. See [RELEASING.md](RELEASING.md) for how releases are built.

## Quick start

### Simulator: no code changes

In the Mac app, click **Inspect a Simulator App…** (⇧⌘L), pick the app and **Relaunch with Lantern**. That's all: no package, no `start()`, nothing in your project changes. Any app you can run in an iOS Simulator works, debug or release build.

Under the hood: Lantern ships the same SDK built as a Simulator library and relaunches the app with it inserted (`SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=… xcrun simctl launch`). The library starts Lantern before the app's `main`, so the first request is already captured. If the app embeds the SDK itself, the inserted copy stays off and the app's own configuration wins.

**Keep Xcode's debugger:** instead of relaunching, add the library to your scheme (Edit Scheme › Run › Arguments › Environment Variables). **Use from Xcode…** in the same sheet copies both lines:

```
DYLD_INSERT_LIBRARIES = ~/Library/Application Support/Lantern/libLanternInject.dylib   (spelled out with your home folder)
```

Every Run in a Simulator then has Lantern inside, debugger attached (Xcode appends its own libraries, such as the Main Thread Checker, to this variable). Lantern unpacks the library there at launch and keeps it in step with its own version. Keep it out of shared schemes, since the path is specific to your Mac. If the file isn't there, the app simply runs without it.

### iPhone (and Simulator with the debugger): the SDK

**1. Add the package** to your app target and pick the **Lantern** product. It has no dependencies:

```swift
.package(url: "https://github.com/chillvanix/Lantern", from: "0.4.1")
```

**2. Start it** in debug builds, as early as possible:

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

That's it — **no Info.plist keys, no permission prompts.** Open Lantern on your Mac: Simulator apps appear right away, devices as soon as they're connected by cable.

No device at hand? Click **Explore the Demo App** in the Mac app: it runs an in-memory fake device that speaks the real protocol.

### Alamofire

Alamofire never uses `URLSession.shared`. Lantern doesn't depend on Alamofire, so it can't ship an `EventMonitor` itself; instead, add this file to your app (it's also in the demo, where CI compiles it):

```swift
#if DEBUG
import Alamofire
import Foundation
import Lantern

/// Shows an Alamofire `Session`'s traffic in Lantern: `Session(eventMonitors: [LanternMonitor()])`.
/// Alamofire still performs every request itself, so pinning, authentication and retries
/// behave exactly as without Lantern.
final class LanternMonitor: EventMonitor {
    let queue = DispatchQueue(label: "lantern.monitor", qos: .utility)

    func request(_ request: Request, didCreateTask task: URLSessionTask) {
        // Upload bodies aren't part of the task's URLRequest.
        let upload = (request as? UploadRequest)?.uploadable
        Lantern.track(task, body: { if case .data(let data)? = upload { data } else { nil } }())
    }

    func request(_ request: Request, didCompleteTask task: URLSessionTask, with error: AFError?) {
        Lantern.track(task, finishedWith: (request as? DataRequest)?.data, error: error)
    }
}
#endif
```

```swift
#if DEBUG
let session = Session(eventMonitors: [LanternMonitor()])
#else
let session = Session()
#endif
```

The monitor only observes: your `Session` still performs every request, so `ServerTrustManager` pinning, authentication and upload progress work as usual, and retries appear as separate rows. Moya uses Alamofire, so the same monitor works there. Any other stack built on `URLSession` tasks reports them the same way with `Lantern.track(_:)`; one that isn't uses `Lantern.recordRequest(_:)` / `recordResponse(_:…)`.

### Configuration

```swift
Lantern.start(.init(
    features: [.defaults, .network, .logs],      // pick inspectors
    capturesSystemLog: true,                     // tail os.Logger / NSLog output
    capturesStandardOutput: true,                // print(), swift-log, Kermit
    appGroups: ["group.com.example.app"],        // extra groups (entitlements are read automatically)
    interceptsAllSessions: false,                // see the pinning note below
    maximumBodySize: 512 * 1024,
    redactedHeaders: ["Authorization", "Cookie"] // [] to see them
))

Lantern.log("Payment declined", level: .error, category: "Checkout")
```

## Security

A debugging backdoor is still a backdoor, so Lantern is built to be safe to leave wired up.

**Nothing on the network can reach it.** By default the SDK listens on `127.0.0.1` only. The Mac reaches a Simulator app through the loopback interface the Simulator shares with it, and a physical device through **usbmuxd** — the same cable tunnel Xcode uses — which connects to the device's own loopback. The test suite checks that the listener refuses connections on the machine's network address.

**No Wi-Fi, on purpose.** Lantern never advertises itself on the network. A wireless mode would need Info.plist keys and a local-network permission prompt in every app that adopts it — and a listener the whole café can see. A cable is a fair price for neither.

**It won't ship.** `Lantern.start()` is a no-op in App Store builds, always. Release, TestFlight, Ad Hoc and Enterprise builds need an explicit `allowsReleaseBuilds: true` (for a staging target), and it never starts inside Xcode Previews or test hosts.

**Nothing before a handshake.** After connecting, the host must say hello with its protocol version. Until it does, the app sends nothing and ignores every command; after 3 seconds it hangs up. A version mismatch gets an explicit `incompatible` reply, and the Mac shows which side to update.

**Defensive on both ends.** Hosts can send at most 1 MB per message to an app; file paths are resolved with symlinks and anything outside the sandbox is refused; the Mac app ignores a link until it receives a valid hello, never traps on duplicate ids in device data, and caps the size of images it decodes. Sensitive headers are redacted by default.

**Threat model, honestly:** on a device, another app could connect to the loopback port while a debug build is running. On a Mac, so can any local process. Both need code already running on your machine, and only debug builds are affected.

## How it works

```mermaid
flowchart LR
    subgraph App["Your app (Lantern SDK)"]
        direction TB
        P1[DefaultsPlugin] & P2[NetworkPlugin] & P3[LogsPlugin] & P4[FilesPlugin] --> R[LanternRuntime<br/>actor]
        R --> L[WireListener<br/>127.0.0.1:47210…]
    end
    subgraph Mac["Lantern for Mac"]
        direction TB
        B[Loopback scan · USBMux] --> W[Workspace]
        W --> S[Session] --> V[SwiftUI views]
    end
    L <-- "loopback TCP via Simulator or usbmuxd<br/>length-prefixed frames: plugin id + JSON" --> S
```

The repository is a Swift package plus two apps:

| Path | What |
|---|---|
| `Sources/LanternKit` | Wire protocol and transport, shared by both sides: `Envelope`, typed `Channel`s, `PlistValue`, `WireConnection` / `WireListener` on Network.framework, a usbmuxd client. Internal: the SDK depends on it, and the Mac app compiles the same sources as its own framework target, so both sides always speak the same protocol. |
| `Sources/Lantern` | The SDK: runtime, plugins, `URLProtocol` interception, log capture. |
| `Inject` | `libLanternInject.dylib`: the SDK's sources (symlinked) built for the Simulator under other module names, plus a constructor that starts it. `Scripts/build-inject.sh` builds it; the Mac app carries it gzipped in `Resources` (an iOS binary as nested code fails Gatekeeper) and unpacks it to Application Support. |
| `Apps/Mac` | The Mac app (SwiftUI, Observation). |
| `Apps/Demo` | *Brew*, a small iOS app that exercises every inspector. |

### Design notes

**Typed messages per plugin.** Each inspector is a `Channel` with its own `HostMessage` and `DeviceMessage` enums. A frame carries the plugin id and that plugin's JSON body, so plugins evolve independently and an older Mac app ignores plugins it doesn't know.

**Actors on Network.framework's own queue.** `WireConnection` is an actor whose executor *is* the `NWConnection`'s serial dispatch queue (`DispatchSerialQueue` as a custom executor). Network callbacks then enter the actor synchronously with `assumeIsolated`: no extra hops, no unordered `Task`s, and frame order is preserved by construction.

**Handshakes before framing.** A `WireConnection` can run a *prelude* over raw bytes before switching to frames. The usbmuxd client uses it to send `Connect` and read the reply on the very socket that then becomes the tunnel.

**Locks where callers are synchronous.** `URLProtocol` callbacks and `Lantern.log` from any thread need an ordered, non-suspending append, so their buffers use `OSAllocatedUnfairLock` rather than an actor. A coalescing `AsyncStream` (`bufferingNewest(1)`) wakes the plugin once per burst, and it ships one batch, so a thousand log lines become one message, not a thousand.

**Capturing every session (opt-in).** `URLProtocol.registerClass` only reaches `URLSession.shared`. With `interceptsAllSessions`, Lantern also wraps the `URLSessionConfiguration.default` / `.ephemeral` getters (by IMP, not by method exchange) to prepend its protocol, so sessions the app creates itself are recorded too.

**`URLProtocol` done carefully.** Client callbacks are delivered on the thread that called `startLoading` (via `CFRunLoopPerformBlock`), so the protocol's state lives on one thread and needs no locks. Only the first `maximumBodySize` bytes of a response are kept; large uploads are spooled to a temporary file instead of memory. History is sent in chunks well under the frame limit.

**Defensive file access.** Paths are resolved against the sandbox root with symlinks resolved; anything that escapes it (`..`, links out) is refused. The tests cover this.

**Swift 6 throughout.** Strict concurrency in the package; the Mac app uses default `MainActor` isolation.

### Works with

| | |
|---|---|
| Platforms | iOS 18+, iPadOS, Mac Catalyst, macOS 15+, tvOS 18+, visionOS 2+. Devices over USB: iPhone and iPad. |
| Networking | `URLSession.shared` automatically; your own sessions via `Lantern.instrument(_:)`; Alamofire / Moya via a ten-line `LanternMonitor`; other `URLSession`-based stacks via `Lantern.track(_:)`; anything else via `Lantern.recordRequest`. GraphQL rows show the operation name. KMP apps using Ktor's Darwin engine: turn on `interceptsAllSessions`. |
| Logging | `os.Logger`, `OSLog`, `NSLog`, `print`, swift-log, CocoaLumberjack's `os_log` logger, Kermit. |
| Storage | `UserDefaults` / `@AppStorage` (incl. App Groups), files of any kind. Databases are shown as files. |
| Not in Xcode Previews or test hosts | `Lantern.start()` does nothing there (set `runsInTests` to override), so previews never show up as phantom apps. |

### Known limitations

- ⚠️ Requests captured through `URLProtocol` are re-issued on `URLSession.shared`, so the original session's delegate never sees authentication challenges. **Certificate pinning implemented in a session delegate is bypassed for intercepted requests** — that's why `interceptsAllSessions` is off by default. (Pulse and Netfox have the same trade-off.)
- For the same reason, a custom session you instrument runs with `URLSession.shared`'s settings: its own cookie storage, `URLCache` and configuration timeouts don't apply (a request's own `timeoutInterval` and cache policy do). Redirects, 307 re-sends and URL protocols the app registered itself behave as without Lantern. For sessions where any of this matters, prefer `LanternMonitor` (Alamofire) or `Lantern.track(_:)`.
- **Upload progress** isn't reported for requests intercepted through `URLProtocol` (the system has no API for it), so progress bars on uploads stay still. Alamofire through `LanternMonitor` is unaffected; for other sessions with upload progress UI, leave them un-instrumented and report them with `Lantern.track(_:)`.
- Streaming responses are delivered intact but recorded when complete.
- Each redirect hop is its own row: a followed 3xx shows as `302 →` with where it went, the next hop follows it. Lantern learns that a redirect was followed only from the system stopping the hop, so if the app cancels a request in the quarter second right after a 3xx arrives, that hop shows as redirected rather than cancelled.
- WebSockets, background `URLSession`s and non-`URLSession` stacks (gRPC, Flutter's `dart:io`) aren't intercepted; report them with `Lantern.recordRequest` if needed.
- `os_log` messages at `.debug` level may be missing: the system doesn't persist them, and Lantern reads the persisted log.
- iOS 18 / macOS 15 is the minimum. The transport runs each connection's actor directly on its Network.framework queue and enters it synchronously from callbacks (`assumeIsolated`); only from these releases can the Swift runtime verify that a dispatch queue is the actor's executor (SE-0424).
- iOS suspends listeners in the background; Lantern re-advertises when the app comes back.
- Inspecting without the SDK works in iOS Simulators only (a library can't be inserted into an app on a device). **Relaunch with Lantern** detaches the app from Xcode's debugger; the scheme variable doesn't. Apple's own apps are skipped.
- Still wrap `import` and `start()` in `#if DEBUG`: the release guard is a safety net, not a reason to link the SDK into release builds.

## Development

```bash
swift test                       # framing, loopback isolation, usbmuxd, interception, plugins
cd Apps && xcodegen generate     # creates Lantern.xcodeproj (LanternMac + LanternDemo schemes)
open Lantern.xcodeproj
```

Run `LanternDemo` in a Simulator and `LanternMac` on your Mac. Pass `-demo` to the Mac app for sample data.

## Roadmap

- Push to physical devices through APNs (token from the SDK, your `.p8` key in the Mac's keychain)
- Log of pushes the app received, with one-click resend
- Keychain inspector
- SQLite / SwiftData table browser
- Request mocking and breakpoints
- Kotlin Multiplatform client for Android apps (same protocol, `adb reverse` instead of usbmuxd)
- Signed, notarised Mac app releases

## License

MIT — see [LICENSE](LICENSE).
