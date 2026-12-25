# How Lantern works

[← Lantern](../README.md)

Lantern has two parts:

- **The Mac app** finds every inspectable app in a Simulator or on a device connected by cable,
  and shows what's inside. In a Simulator it can inspect any app as it is: pick it, and Lantern
  relaunches it with the inspector inside.
- **The SDK**, a small Swift package for an app's debug builds, needed on a physical device. It
  listens on the device's loopback interface and answers questions about the app.

```mermaid
flowchart LR
    subgraph App["Your app (Lantern SDK)"]
        direction TB
        P1[DefaultsPlugin] & P2[NetworkPlugin] & P3[LogsPlugin] & P4[FilesPlugin] & P5[DatabasePlugin] --> R[LanternRuntime<br/>actor]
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
| `Sources/LanternKit` | Wire protocol and transport, shared by both sides: `Envelope`, typed `Channel`s, `PlistValue`, `WireConnection` / `WireListener` on Network.framework, a usbmuxd client, and the read-only `SQLiteReader` with `SandboxRoots` (both sides read databases). Internal: the SDK depends on it, and the Mac app compiles the same sources as its own framework target, so both sides always speak the same protocol. |
| `Sources/Lantern` | The SDK: runtime, plugins, `URLProtocol` interception, log capture. |
| `Sources/LanternHost` | The Mac app's model below the UI: requests that wait for the app's answer (`AppConnection`, `ReplyRouter`), the response mock store with its checks, where a session's databases are read from (`DatabaseSources`), the bounded request log (`TransactionLog`), downloads (`FileDownload`), JSON as text (`JSONText`) and what a relaunched app's session takes over (`Continuity`). Shared by the window and the MCP tools; a package target so `swift test` covers it. |
| `Sources/LanternMCP` | The MCP server: JSON-RPC, the tool catalog over a narrow `LanternInspector` seam, the Unix-socket transport, and the `lantern-mcp` bridge (`Sources/lantern-mcp`). Built into the Mac app like LanternKit; no product, so app developers never see it. |
| `Inject` | `libLanternInject.dylib`: the SDK's sources (symlinked) built for the Simulator under other module names, plus a constructor that starts it. `Scripts/build-inject.sh` builds it; the Mac app carries it gzipped in `Resources` (an iOS binary as nested code fails Gatekeeper) and unpacks it to Application Support. |
| `Apps/Mac` | The Mac app (SwiftUI, Observation). |
| `Apps/Demo` | *Brew*, a small iOS app that exercises every inspector. |

The wire protocol is specified for any language in [docs/protocol](protocol/README.md):
framing, handshake, every message's exact JSON, limits, and discovery.
[Tests/Fixtures/protocol](../Tests/Fixtures/protocol) holds a golden sample of every message,
recorded from the Swift models and checked both ways by `swift test`; other implementations
are tested against the same files.

## Design notes

**Typed messages per plugin.** Each inspector is a `Channel` with its own `HostMessage` and `DeviceMessage` enums. A frame carries the plugin id and that plugin's JSON body, so plugins evolve independently and an older Mac app ignores plugins it doesn't know.

**Actors on Network.framework's own queue.** `WireConnection` is an actor whose executor *is* the `NWConnection`'s serial dispatch queue (`DispatchSerialQueue` as a custom executor). Network callbacks then enter the actor synchronously with `assumeIsolated`: no extra hops, no unordered `Task`s, and frame order is preserved by construction.

**Handshakes before framing.** A `WireConnection` can run a *prelude* over raw bytes before switching to frames. The usbmuxd client uses it to send `Connect` and read the reply on the very socket that then becomes the tunnel.

**Databases: read where the files are.** A Simulator app's container is on the Mac's disk, so the Mac reads its databases there (`ContainerDatabases`): no code in the app's process, and they stay readable after it quits. On a device the SDK's `DatabasePlugin` reads them and answers over the `database` channel (`AppDatabases`). Both use `SQLiteReader` from LanternKit, so they answer identically: a read-only connection per statement (a held one would keep the app's WAL from being checkpointed), a short lock wait, a 5-second interrupt. The open database is shown live by comparing its files' size and date twice a second (`DatabaseFingerprint`): on the Mac for a container, in the app (`database.watch` / `changed`) otherwise, and only while the tab is open. File-system events were the other option, but SQLite deletes and recreates the `-wal` file, which a watched descriptor doesn't survive. Reads run on a queue of their own rather than on Swift's shared thread pool, which in the app is the app's too; on the Mac, the app's `changed` messages reach a standing listener in `ReplyRouter` instead of a request, so none is lost between two waits.

**Locks where callers are synchronous.** `URLProtocol` callbacks and `Lantern.log` from any thread need an ordered, non-suspending append, so their buffers use `OSAllocatedUnfairLock` rather than an actor. A coalescing `AsyncStream` (`bufferingNewest(1)`) wakes the plugin once per burst, and it ships one batch, so a thousand log lines become one message, not a thousand.

**Capturing every session (opt-in).** `URLProtocol.registerClass` only reaches `URLSession.shared`. With `interceptsAllSessions`, Lantern also wraps the `URLSession(configuration:…)` factories (by IMP, not by method exchange) and hands each new session a copy of its configuration with Lantern's protocol added, so sessions the app creates itself are recorded too, even when the app set its own `protocolClasses`. Protocols the app put there still come first; background sessions are left alone.

**Mocks in the same place.** A matching rule is answered inside `LanternURLProtocol` through the same client callbacks a real response takes, so the app, its session delegate and the recorder all see an ordinary response. Rules travel as one `setMocks` message per host and are looked up under a lock on the protocol's thread.

**`URLProtocol` done carefully.** Client callbacks are delivered on the thread that called `startLoading` (via `CFRunLoopPerformBlock`), so the protocol's state lives on one thread and needs no locks. Only the first `maximumBodySize` bytes of a response are kept; large uploads are spooled to a temporary file instead of memory. History is sent in chunks well under the frame limit.

**Defensive file access.** Paths are resolved against the sandbox root with symlinks resolved; anything that escapes it (`..`, links out) is refused. The tests cover this.

**Swift 6 throughout.** Strict concurrency in the package; the Mac app uses default `MainActor` isolation.
