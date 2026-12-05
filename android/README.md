# Lantern for Android

The Android side of [Lantern](../README.md): an SDK that lets the Lantern host apps (Mac and
Windows) look inside a running Android app, the Kotlin implementation of the
[wire protocol](../docs/protocol.md), and what a desktop host needs to reach Android apps
through adb.

> **Status.** The protocol (passing every golden fixture), the transport, the SDK's runtime
> with its handshake, host-side discovery, and all five inspectors of the iOS SDK —
> preferences, network (with response mocks), logs, files and push (with delivery) — are in
> place.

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

### Without the SDK

Any debuggable app can be inspected without adding anything to it: Lantern's agent puts the
SDK into the app's process and restarts it (Android 10 or newer). On the Mac, that is
**Inspect an Android App…** in Lantern; from a terminal, the CLI below. See
[docs/android-no-sdk.md](../docs/android-no-sdk.md) for how it works and exactly what it covers.

```bash
./gradlew -q :host:agent --args="relaunch com.example.app"   # or list, attach <package>
```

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

### Logging

Logcat needs no setup: Lantern reads the app's own lines, `System.out` and `System.err`
included. For lines with the file and line they came from, and levels Logcat lacks:

```kotlin
Lantern.log("Checkout started")                                        // info, category "App"
Lantern.log("Payment declined", LogLevel.Error, category = "Checkout") // also written to Logcat

Timber.plant(Timber.DebugTree(), LanternTree())                        // Timber, with call sites
```

`LanternTree` is optional; the SDK only compiles against Timber. Both are in `lantern-no-op`,
doing nothing.

### Push

Nothing to set up either. A host's push reaches the app the way FCM would: an app with
Firebase Messaging gets it in its `FirebaseMessagingService`; any other app gets it as a
notification Lantern shows for it. On Android 13 and later the app needs the
`POST_NOTIFICATIONS` permission to show notifications, as it does for FCM.

## Inspectors

| Inspector | Plugin | What a host sees and does |
|---|---|---|
| Preferences | `DefaultsPlugin` | Every `SharedPreferences` file and every DataStore Preferences file as a suite, with real types; live updates; edits with the type the host chose. |
| Network | `NetworkPlugin` | Every request of the clients given Lantern: method, URL, headers (secrets redacted), status, timing, the first 1 MiB of each body, redirects and cancellations; response mocks that answer without the network. |
| Logs | `LogsPlugin` | The app's own Logcat (`android.util.Log`, native logging, `System.out`/`System.err`), `Lantern.log` and Timber, each line once, with its level; the newest 5,000 lines. |
| Files | `FilesPlugin` | The data directory (`files`, `cache`, `databases`, `shared_prefs`, `no_backup`, …), plus `@external`, `@media` and `@device-protected`: list, preview (8 MiB), download in 4 MiB chunks, delete. |
| Push | `PushPlugin` | The notification permission, whether Firebase Messaging registers, the notifications on screen; clearing them; delivering a push (an FCM message) through Firebase or as a notification. |

**Overview.** A host's overview of an Android app is built the same way as for an iOS app,
from the same messages: the app and device from `AppInfo` (§10.1), the tools in the iOS order
(defaults, network, logs, files, push), and its counters from the channels — requests and
failed requests from the network history, log entries and errors logged (level error or fault:
Logcat `E`, `F`/`A`, and `Lantern.log` at those levels; `System.err` lines are warnings, so,
like stderr on iOS, they don't count) from the logs, and keys from the standard preferences
suite.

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

**Logs** (protocol §7.4, §10.4). The buffer and its messages are the Swift SDK's: the newest
5,000 lines, `history` then `append` chunks of 2 MiB for a host that connects, live batches
after that.

- **Logcat** is read by a `logcat` child process limited to the app's pid (an app may read its
  own lines without a permission), from the process start, so nothing logged before a host
  connects is lost. It is read in binary (`logcat -B`, `LogcatBinaryReader`): every record
  carries its exact length, so a multi-line message — a stack trace — stays one entry, and
  the last line needs no next one to end it. The text formats repeat a header on every line
  of a message and would have to be glued back together by guessing.
- **Supervised.** When `logcat` dies (the system kills it, a buffer is cleared), `LogcatTail`
  starts another after a pause that doubles while it keeps failing (0.5 s up to 30 s).
  `LogcatCursor` resumes a second before the newest line seen and skips what was already
  delivered, as the Swift SDK's unified-log poller does, because several threads can log in
  the same instant and a burst isn't always stored in time order.
- **`System.out` and `System.err`** reach Logcat by Android's own redirection, under those
  tags (info and warning), so they are read there rather than by replacing the streams; they
  keep reaching Logcat and Android Studio unchanged.
- **Each line once.** `Lantern.log` keeps its line at once and also writes it to Logcat;
  `LanternTree` keeps Timber's line, and a planted `DebugTree` writes it to Logcat too.
  `EchoSuppressor` recognises those copies by priority, tag, message and the time they were
  logged (within 2 s, however late the reader is), including the pieces Logcat cuts a long
  message into. This is the Android form of the Swift SDK skipping its own subsystem and
  the unified log's echo on stderr. Lantern's own diagnostics (tag `Lantern`) are skipped.

**Push** (protocol §7.6, §10.5). `PushPlugin` speaks the protocol; `AndroidNotifications`
is the platform side.

- **Status**: `POST_NOTIFICATIONS` as `granted`, `deniedCanAskAgain`, `notGranted` or
  `notRequired`; whether notifications are on; whether Firebase Messaging is set to register
  (`isAutoInitEnabled`); and the app's notifications on screen, newest first, at most 50, with
  their channel.
- **Delivery through Firebase.** The SDK has no Firebase dependency and uses no Firebase class
  to deliver. It sends the broadcast Google Play services sends — an explicit
  `com.google.android.c2dm.intent.RECEIVE` to Firebase's receiver, the message in Firebase's
  own extras (`gcm.n.*` for the notification, `google.*` for the delivery) — and Firebase
  takes it from there exactly as with a real push: on its own threads, starting or binding to
  the app's service even in the background, calling `onMessageReceived` or showing the
  notification itself. That broadcast is the contract between Play services and every
  installed Firebase, so it can't change under an app; the receiver's permission is Play
  services' own, which Android waives for an app sending to itself. The one reflective call,
  `FirebaseMessaging.getInstance().isAutoInitEnabled()`, is kept by the SDK's R8 rule.
- **Delivery without Firebase**: a notification built as Firebase builds one — title, body and
  image (1 MiB, 5 s), on the payload's channel if the app created it, else `lantern_push`; a
  `tag` replaces the earlier notification; tapping opens the `click_action` activity or the
  launch activity with the `data` entries as extras. A data-only message has nothing to show
  and fails with a reason.
- **Templates.** [`Tests/Fixtures/push/android-templates.json`](../Tests/Fixtures/push/android-templates.json)
  is the Android counterpart of each iOS template the hosts offer; the SDK's tests deliver
  every one.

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
| `:lantern` | Android library | The SDK: `Lantern`, its AndroidX Startup initializer, the runtime, the plugin interface, `ChangeBuffer`, and the inspectors (`defaults`, `network`, `logs`, `files`, `push`). |
| `:lantern-no-op` | Android library | The SDK's public API, empty, for release builds. |
| `:demo` | Android app | *Brew*, a button for everything Lantern inspects (the twin of `Apps/Demo`). |
| `:agent` | Android app, never installed | Lantern's agent for apps without the SDK: a JVMTI agent in C++ that starts the SDK (`:lantern`, unchanged) inside any debuggable app. Its APK is the bundle hosts push. |
| `:demo-nosdk` | Android app | *Brew NoSDK*, an app with no Lantern code (the twin of `Apps/DemoNoSDK`), to try the agent on. |

Dependencies point one way: `:lantern` and `:host` → `:transport` → `:protocol`. Nothing in
`:protocol` or `:transport` knows about Android; the SDK reaches the platform only through
small interfaces at its edge (`PeerServer`, `AppDescriber`, `WireSocket`, `LogcatLauncher`,
`NotificationSystem`), which is also what lets its runtime and plugins run in JVM tests.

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
./gradlew -q :host:agent --args="relaunch dev.lantern.demo.nosdk"           # the agent, by hand
```

`:host:deviceTest` installs the demo, finds its socket, forwards a port to it with adb and
completes the handshake from your machine; then it edits the demo's DataStore, reads its
files, and sends it a push, whose log lines come back once each, the way a host does. It also installs a `nonDebuggable` build of the
demo, which contains the real SDK, and checks that it never listens. `AndroidAgentDeviceTest`
relaunches Brew NoSDK with the agent and reads its preferences, Logcat and OkHttp calls, and
checks the agent's refusals (an app that isn't debuggable; an app with the SDK, which wins).

Building `:agent` needs the NDK and CMake versions of the version catalog (AGP installs them
when missing) and a JDK, whose `include/jvmti.h` the native build compiles against.
