# The SDK

[← Lantern](../README.md)

The Swift package is what Lantern needs on a physical device, and what lets you keep Xcode's debugger attached in a Simulator. Without it, Lantern can still inspect any Simulator app (see the [README](../README.md#quick-start)).

## Add it to your app

**1. Add the package** to your app target and pick the **Lantern** product. It has no dependencies:

```swift
.package(url: "https://github.com/chillvanix/Lantern", from: "0.6.1")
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

## Alamofire and Moya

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

The monitor only observes: your `Session` still performs every request, so `ServerTrustManager` pinning, authentication and upload progress work as usual, and retries appear as separate rows. Moya uses Alamofire, so the same monitor works there.

To **mock** Alamofire or Moya responses, turn on `interceptsAllSessions` instead (see the pinning note below): Lantern then sits inside their sessions too. Keeping the monitor is fine; it skips requests Lantern already intercepted, so nothing is listed twice. Any other stack built on `URLSession` tasks reports them the same way with `Lantern.track(_:)`; one that isn't uses `Lantern.recordRequest(_:)` / `recordResponse(_:…)`.

## Configuration

```swift
Lantern.start(.init(
    features: [.defaults, .network, .logs],      // pick inspectors
    capturesSystemLog: true,                     // tail os.Logger / NSLog output
    capturesStandardOutput: true,                // print(), swift-log, Kermit
    appGroups: ["group.com.example.app"],        // extra groups (entitlements are read automatically)
    interceptsAllSessions: false,                // every session, for mocks too; see the pinning note below
    maximumBodySize: 512 * 1024,
    redactedHeaders: ["Authorization", "Cookie"] // [] to see them
))

Lantern.log("Payment declined", level: .error, category: "Checkout")
```

## Works with

| | |
|---|---|
| Platforms | iOS 18+, iPadOS, Mac Catalyst, macOS 15+, tvOS 18+, visionOS 2+. Devices over USB: iPhone and iPad. |
| Networking | `URLSession.shared` automatically; your own sessions via `Lantern.instrument(_:)`; Alamofire / Moya via a ten-line `LanternMonitor`, or `interceptsAllSessions` to mock them too; other `URLSession`-based stacks via `Lantern.track(_:)`; anything else via `Lantern.recordRequest`. GraphQL rows show the operation name. KMP apps using Ktor's Darwin engine: turn on `interceptsAllSessions`. |
| Logging | `os.Logger`, `OSLog`, `NSLog`, `print`, swift-log, CocoaLumberjack's `os_log` logger, Kermit. |
| Storage | `UserDefaults` / `@AppStorage` (incl. App Groups), files of any kind, SQLite databases (Core Data, SwiftData, GRDB, plain SQLite) as tables, read-only. |
| Not in Xcode Previews or test hosts | `Lantern.start()` does nothing there (set `runsInTests` to override), so previews never show up as phantom apps. |

## Known limitations

- ⚠️ Requests captured through `URLProtocol` are re-issued on `URLSession.shared`, so the original session's delegate never sees authentication challenges. **Certificate pinning implemented in a session delegate is bypassed for intercepted requests** — that's why `interceptsAllSessions` is off by default. (Pulse and Netfox have the same trade-off.)
- For the same reason, a custom session you instrument runs with `URLSession.shared`'s settings: its own cookie storage, `URLCache` and configuration timeouts don't apply (a request's own `timeoutInterval` and cache policy do). Redirects, 307 re-sends and URL protocols the app registered itself behave as without Lantern. For sessions where any of this matters, prefer `LanternMonitor` (Alamofire) or `Lantern.track(_:)`.
- **Upload progress** isn't reported for requests intercepted through `URLProtocol` (the system has no API for it), so progress bars on uploads stay still. Alamofire through `LanternMonitor` is unaffected; for other sessions with upload progress UI, leave them un-instrumented and report them with `Lantern.track(_:)`.
- Streaming responses are delivered intact but recorded when complete. An intercepted task's `suspend()` holds back what the app receives, not the transfer: Lantern keeps downloading into memory. For large downloads that pause, leave the session un-instrumented and report it with `Lantern.track(_:)`.
- A request body given as a stream (`httpBodyStream`) is read to its end before the request is sent. For a body produced while it's sent, a live audio stream say, use `Lantern.track(_:)` too.
- `print()` and stderr output pass through Lantern on the way to Xcode's console. A normal exit waits for the last of it; if the app crashes, lines printed in its very last moment can be missing. Set `capturesStandardOutput: false` while chasing such a crash.
- **Mocks** apply only to requests Lantern intercepts (see [Mocking responses](mocking.md)), and only once Lantern has connected. The app listens as soon as `start()` returns; in a Simulator it then rings Lantern, which connects at once, so its rules are in place about 30 ms after `start()`, before the first screen's requests. On a device Lantern finds the app by probing it ten times a second. A request made before the rules arrive still goes to the network. A 3xx in a rule is delivered as is, not followed. All of an app's rules, bodies included, must fit in 1 MB; Lantern warns when they don't. **Mock This Response…** is off for responses Lantern only kept part of (over `maximumBodySize`).
- Each redirect hop is its own row: a followed 3xx shows as `302 →` with where it went, the next hop follows it. Lantern learns that a redirect was followed only from the system stopping the hop, so if the app cancels a request in the quarter second right after a 3xx arrives, that hop shows as redirected rather than cancelled.
- WebSockets work as without Lantern but aren't recorded, and background `URLSession`s and non-`URLSession` stacks (gRPC, Flutter's `dart:io`) aren't intercepted either; report them with `Lantern.recordRequest` if needed.
- Push notifications are inspected in apps and app extensions only, not in a command-line tool or an unbundled `swift run`. A Mac app without the sandbox shares its Preferences folder with every other app, so of the defaults suites there Lantern offers those whose name starts with the app's bundle ID, and its App Groups.
- `os_log` messages at `.debug` level may be missing: the system doesn't persist them, and Lantern reads the persisted log.
- iOS 18 / macOS 15 is the minimum. The transport runs each connection's actor directly on its Network.framework queue and enters it synchronously from callbacks (`assumeIsolated`); only from these releases can the Swift runtime verify that a dispatch queue is the actor's executor (SE-0424).
- iOS suspends listeners in the background; Lantern re-advertises when the app comes back.
- Inspecting without the SDK works in iOS Simulators only (a library can't be inserted into an app on a device). **Relaunch with Lantern** detaches the app from Xcode's debugger; the scheme variable doesn't. Apple's own apps are skipped.
- **Databases** are read, never written: statements that could change data are refused. Encrypted databases (SQLCipher), Realm (not SQLite) and in-memory databases can't be read. Each statement stops after 5 seconds (1 second on a database without a write-ahead log, which GRDB's `DatabaseQueue` and plain SQLite use by default: reading it holds the app's commits back) and a result after 1,000 rows; text and blobs over 64 KB are cut. `ATTACH` and pragmas that set something are refused. While the Database tab shows a database, the SDK checks its files' size and date twice a second to report writes, and stops when the tab closes. Turning off `.database` in `features` only affects devices: a Simulator app's databases are read from its container by the Mac.
- Still wrap `import` and `start()` in `#if DEBUG`: the release guard is a safety net, not a reason to link the SDK into release builds.
