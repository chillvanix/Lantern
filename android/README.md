# Lantern for Android

The Android side of [Lantern](../README.md): an SDK that lets the Lantern host apps (Mac and
Windows) look inside a running Android app, the Kotlin implementation of the
[wire protocol](../docs/protocol.md), and what a desktop host needs to reach Android apps
through adb.

> **Status.** The protocol (passing every golden fixture), the transport, the SDK's runtime
> with its handshake, host-side discovery, and three inspectors — preferences, network (with
> response mocks) and files — are in place. Logs and push are built on the same runtime next.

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

### Editing a DataStore

Lantern shows Jetpack DataStore Preferences files without any setup, read-only. To edit one
from the host, hand Lantern the app's instance where the app creates it:

```kotlin
val Context.settings by preferencesDataStore(name = "settings")

Lantern.registerDataStore("settings", context.settings) // also in lantern-no-op, doing nothing
```

DataStore allows one instance per file in a process, so Lantern never opens a DataStore of its
own: it writes through the app's instance, and the app sees every change at once. The SDK
only compiles against DataStore; it never adds it to an app.

### Recording HTTP

Android has no process-wide hook like iOS's `URLProtocol`, so each HTTP client is given
Lantern once, where the app builds it:

```kotlin
// OkHttp, and Retrofit with it
val client = OkHttpClient.Builder()
    .addInterceptor(authInterceptor)
    .addLantern() // last: it records what the interceptors before it added
    .build()

// Ktor, on its OkHttp engine
val ktor = HttpClient(OkHttp) { engine { config { addLantern() } } }

// HttpURLConnection: wrap it before connecting, and use what comes back
val connection = Lantern.track(URL(url).openConnection() as HttpURLConnection)
```

Both are in `lantern-no-op` too, where they leave the client alone. The SDK only compiles
against OkHttp; it never adds it to an app.

## Inspectors

| Inspector | Plugin | What a host sees and does |
|---|---|---|
| Preferences | `DefaultsPlugin` | Every `SharedPreferences` file and every DataStore Preferences file as a suite, with real types; live updates; edits with the type the host chose. |
| Network | `NetworkPlugin` | Every request of the clients given Lantern: method, URL, headers (secrets redacted), status, timing, the first 1 MiB of each body, redirects and cancellations; response mocks that answer without the network. |
| Files | `FilesPlugin` | The data directory (`files`, `cache`, `databases`, `shared_prefs`, `no_backup`, …), plus `@external`, `@media` and `@device-protected`: list, preview (8 MiB), download in 4 MiB chunks, delete. |

**Preferences** (protocol §7.2, §10.2). The standard suite is the default `SharedPreferences`
file, `<package>_preferences`; every other `shared_prefs/<name>.xml` is the suite `<name>`, and
`files/datastore/<name>.preferences_pb` is `datastore/<name>`. Each Android type keeps its own
kind on the wire — `Int` is `integer`, `Long` is `long`, `Float` is `float`, `Set<String>` is
`stringSet` — so a value goes back with exactly the type it had. A write the store can't hold
(an `integer` beyond 32 bits, a `double` in `SharedPreferences`, any write to an unregistered
DataStore) is refused with `failure`, and changes nothing.

- Live updates come from the stores themselves: an `OnSharedPreferenceChangeListener`, a
  registered DataStore's `data` flow, or — for an unregistered DataStore file — a
  `FileObserver` on its folder. Snapshots are coalesced to one per suite every 200 ms.
- Unregistered DataStore files are read with a small reader of DataStore's protobuf file
  format (`PreferencesFileFormat`), not with DataStore's serializer: the file format can't
  change under existing apps, while the serializer's Kotlin API did between releases. Its
  tests hold it to files the real DataStore writes.
- `DefaultsPlugin` speaks only the protocol; each kind of store is a `PreferenceStore`, and
  `AndroidPreferenceCatalog` decides which store a suite name means.

**Network** (protocol §7.3, §10.7). The recorder (`NetworkRecorder`) has the Swift SDK's
limits: 1,000 transactions or 64 MiB of bodies, the first 1 MiB of each body, and the same
redacted headers (`Authorization`, `Proxy-Authorization`, `Cookie`, `Set-Cookie`,
`X-API-Key`). The hooks only translate between an HTTP stack and the recorder:

- **OkHttp and Ktor** go through one application interceptor (`LanternInterceptor`), the only
  kind that may answer without the network. Bodies are captured as they stream past, not read
  ahead: the request body as OkHttp writes it, the response body as the app reads it, so the
  transaction ends with the app's last byte and memory stays at the prefix however large the
  body. Redirects and authentication retries happen inside OkHttp; they come back as the
  response's chain of `priorResponse`s and are recorded one transaction per hop, with
  `redirectedTo` on each followed 3xx, as on iOS. A hop shows the request body only if it
  carried one (a 303 after a POST is a GET without it), and no response body: OkHttp
  discards a hop's body before the interceptor sees the chain. A cancelled call
  (`Call.cancel()`, a cancelled Ktor coroutine) is recorded as `cancelled`; any other
  exception thrown below Lantern fails the row with its message.
- **HttpURLConnection** is wrapped (`Lantern.track`) rather than caught through
  `URL.setURLStreamHandlerFactory`: that factory can be set once per process and libraries
  take it, and the platform handlers it would have to delegate to are hidden classes. The
  wrapper commits when the platform's connection would (connect, write, read), forwards
  everything else, and records `disconnect()` before the response, or in the middle of the
  body, as `cancelled`. The platform follows redirects out of sight, so the final URL is
  kept in an `X-Lantern-Final-URL` header, the Swift SDK's convention for the same case.
  An app that only checks a status and drops the connection, without reading the body,
  closing it or disconnecting, gives no signal at all; the row still ends, as on iOS, once
  the garbage collector finds the connection unreachable (`UnreachableWatcher`), and its
  duration ends when the response arrived.
- **No `EventListener`.** The protocol carries a start date and a duration, which the
  interceptor measures itself, and an OkHttp client has a single listener slot, which is the
  app's.
- **Mocks** (`ResponseMocks`) use `MockRule.matches` from `:protocol`, the matcher a desktop
  host shares. Host data is clamped (status 100…599, delay 0…60 s), each host's rules leave
  with it, and a matched request never reaches the network: the response is built in the
  interceptor or the wrapper. A delay can be cancelled; it ends within 20 ms of the cancel.
  A 3xx from a rule is delivered as is, not followed.

**Files** (protocol §7.5, §10.3). Paths are relative; `SandboxPaths` is the one place that
turns them into files. It resolves `..` and then every symbolic link, and refuses anything
that ends up outside its root, so neither `../../etc` nor a link to `/system` leads out. A
link is listed as itself, deleting it removes the link and never its target, a link that
points nowhere is never followed, and a root can't be deleted. Reads are bounded (an 8 MiB
preview; 4 MiB per chunk, one request in flight), and every file operation runs on
`Dispatchers.IO`.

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
| `:lantern` | Android library | The SDK: `Lantern`, its AndroidX Startup initializer, the runtime, the plugin interface, `ChangeBuffer`, and the inspectors (`defaults`, `files`). |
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
completes the handshake from your machine; then it edits the demo's DataStore and reads its
files the way a host does. It also installs a `nonDebuggable` build of the
demo, which contains the real SDK, and checks that it never listens.
