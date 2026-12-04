# Lantern for Android

The Android side of [Lantern](../README.md): an SDK that lets the Lantern host apps (Mac and
Windows) look inside a running Android app, the Kotlin implementation of the
[wire protocol](../docs/protocol.md), and what a desktop host needs to reach Android apps
through adb.

> **Status.** The foundation is in place: the protocol (passing every golden fixture), the
> transport, the SDK's runtime with its handshake, and host-side discovery. The inspectors —
> preferences, network, logs, files, push — are built on it next; until then an app
> introduces itself and lists no plugins.

## Setup

```kotlin
// app/build.gradle.kts
debugImplementation("dev.lantern:lantern:0.5.0")         // starts with the app process
releaseImplementation("dev.lantern:lantern-no-op:0.5.0") // the same API, doing nothing
```

That is the whole setup: AndroidX Startup starts Lantern with the process, before
`Application.onCreate`. No permission is added. Inside this repository, use
`project(":lantern")` and `project(":lantern-no-op")`; the artifacts aren't on Maven Central yet.

To start it yourself instead, remove the initializer and call `start` where you like:

```xml
<provider android:name="androidx.startup.InitializationProvider"
    android:authorities="${applicationId}.androidx-startup" tools:node="merge">
    <meta-data android:name="dev.lantern.android.LanternInitializer" tools:node="remove" />
</provider>
```

```kotlin
Lantern.start(this) // in Application.onCreate
```

Then connect the device or start an emulator, open Lantern on the Mac or PC, and the app
shows up in its sidebar.

## Safety

- **Debug builds only.** `Lantern.start` refuses unless the app is debuggable
  (`ApplicationInfo.FLAG_DEBUGGABLE`), the flag a store build can't have; there is no switch
  to override it. Release builds should use `lantern-no-op` anyway, which contains no
  inspector at all.
- **No network.** The app listens on a Unix socket in the abstract namespace, not on a port,
  and needs no `INTERNET` permission for it.
- **Only adb and the app itself.** Every process on a device can reach an abstract socket, so
  the SDK checks the connecting process's uid before reading a byte: root and shell (adb,
  which carries `adb forward` connections) and the app's own uid get in; other apps don't.

## Architecture

```mermaid
flowchart LR
    subgraph Device["Android device or emulator"]
        direction TB
        Plugins["Plugins<br/>(DevicePlugin)"] --> Runtime["LanternRuntime<br/>confined dispatcher"]
        Runtime --> Socket["LocalSocketServer<br/>@lantern_&lt;package&gt;_&lt;pid&gt;"]
    end
    subgraph Desktop["Mac or Windows host"]
        direction TB
        Adb["Adb · AndroidSocketTable"] --> Handshake["HostHandshake"]
    end
    Socket <-- "adb forward tcp:N localabstract:…<br/>frames: plugin id + JSON" --> Handshake
```

| Module | Kind | What |
|---|---|---|
| `:protocol` | Kotlin Multiplatform (jvm, android) | The wire protocol of [docs/protocol.md](../docs/protocol.md): every channel's messages, `PlistValue`, the JSON rules of Swift's `Codable`, framing. No platform code, so the SDK and desktop hosts share it. |
| `:transport` | Kotlin/JVM | `WireConnection`: frames over any stream pair, with coroutines. `TcpWireSocket` for hosts. |
| `:host` | Kotlin/JVM | For desktop hosts: `Adb` (devices, `/proc/net/unix`, forwards), `AndroidSocketTable`, `HostHandshake`. |
| `:lantern` | Android library | The SDK: `Lantern`, its AndroidX Startup initializer, the runtime, the plugin interface, `ChangeBuffer`. |
| `:lantern-no-op` | Android library | The SDK's public API, empty, for release builds. |
| `:demo` | Android app | *Brew*, a button for everything Lantern inspects (the twin of `Apps/Demo`). |

Dependencies point one way: `:lantern` and `:host` → `:transport` → `:protocol`. Nothing in
`:protocol` or `:transport` knows about Android; the SDK reaches the platform only through
small interfaces at its edge (`PeerServer`, `AppDescriber`, `WireSocket`), which is also what
lets its runtime run in JVM tests over loopback TCP.

### The wire, in Kotlin

The protocol's JSON is what Swift's synthesized `Codable` writes, and it differs from
kotlinx.serialization's defaults in a handful of places. Each difference is handled in one
explicit place rather than by configuration that hides it:

- **Messages are one-key objects** (`{"fetch":{"suite":"x"}}`, `{"clear":{}}`):
  `MessageSerializer` lists each sealed message type's cases by their wire names.
- **Scalars** (`coding/WireScalars.kt`): dates as milliseconds since 1970, `Data` as padded
  base64 in an immutable `ByteString`, UUIDs written uppercase, non-finite decimals as
  `"NaN"`/`"+Infinity"`/`"-Infinity"`, and a `Float` in its own shortest form.
- **`PlistValue`** is coded by hand as `{"type","value"}`, reading integers from the JSON text
  so `9007199254740993` survives, and never taking `1` for `true`.
- Optional fields that are `null` are omitted; unknown keys are ignored (`WireJson`).

The [golden fixtures](../Tests/Fixtures/protocol) recorded from the Swift models are the
contract: `:protocol`'s tests read them where they live and check every message both ways
(decode → encode, and Kotlin-built samples → encode), every frame byte for byte, and that
every invalid frame is refused.

### The SDK's runtime

`LanternRuntime` mirrors the Swift SDK's actor. Its state lives on a dispatcher that runs one
coroutine at a time — the Kotlin form of an actor — while socket I/O runs on
`Dispatchers.IO`, so writing to one slow host never blocks the others' bookkeeping.

- **Handshake** (protocol §6): silent until the host's hello; a host that says nothing for
  3 s is dropped; a version mismatch is answered with `incompatible` and closed; otherwise
  `hello(AppInfo)`, then each plugin's initial state, while live broadcasts for that host wait
  until it is out.
- **Lifetimes**: everything runs in one scope. `stop()` closes the server and every connection
  synchronously, which ends the blocking reads and accepts that cancellation alone can't, so
  the next `start()` can bind the same socket name at once.
- **Plugins** implement `DevicePlugin` (`activate`, `peerDidConnect`, `receive`,
  `peerDidDisconnect(isLast)`, `deactivate`) and talk through a `Hub`. A plugin's failure is
  logged and contained.
- **Backpressure**: a connection reads its next frame only after the previous one was
  handled, and frames over the limits (1 MiB from a host) close the connection before their
  payload is allocated. `ChangeBuffer` bounds what plugins keep by count and by bytes.

## Development

Requirements: JDK 17 or newer, the Android SDK (platform 37), and `ANDROID_HOME` pointing at it.

```bash
./gradlew build                                        # every module, unit tests, lint
ANDROID_SERIAL=emulator-5554 ./gradlew :lantern:connectedDebugAndroidTest   # SDK on a device
ANDROID_SERIAL=emulator-5554 ./gradlew :host:deviceTest                     # host ↔ demo over adb
./gradlew :demo:installDebug                           # Brew on the device
```

`:host:deviceTest` installs the demo, finds its socket, forwards a port to it with adb and
completes the handshake from your machine. It also installs a `nonDebuggable` build of the
demo, which contains the real SDK, and checks that it never listens.
