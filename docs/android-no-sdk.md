# Lantern for Android apps without the SDK

Lantern can look inside a debuggable Android app that was never built with it, the way the
Mac app's **Inspect a Simulator App…** does for iOS apps (`Inject/`). A host pushes *Lantern's
agent* into the app and starts the app again with it. The agent is a JVMTI agent: a native
library that ART loads into the app's process. It starts the SDK's own code inside the app.
From then on the app listens and answers like an app with the SDK, and hosts find it the
usual way ([protocol §2.3](protocol.md#23-android-devices-and-emulators-adb-and-an-abstract-socket)).

- **Code:** `android/agent` (the agent); the host side twice, once per host language:
  `android/host/.../agent` (`AgentLauncher`, Kotlin, for JVM hosts such as Windows) and
  `Sources/LanternHost/Android/Agent` (`AndroidAgentLauncher`, Swift, for the Mac app).
- **Sample app:** `android/demo-nosdk` (*Brew NoSDK*, an app with no Lantern code, the twin
  of `Apps/DemoNoSDK`).

## Using it

**In the Mac app:** **File › Inspect Android App…** (⌥⇧⌘L) lists each device's apps, with the
ones that aren't debuggable dimmed and explained, and starts the chosen one with **Relaunch with
Lantern** or **Attach**. The app is selected in the sidebar once it connects. Agents do the same
through the MCP tools `android_apps_list` and `android_relaunch_with_lantern` ([mcp.md](mcp.md)).

The Mac app carries the bundle in its resources: `Scripts/build-android-agent.sh` runs
`./gradlew :agent:agentBundle` in a build phase (Release builds require a JDK and the Android
SDK; Debug builds without them warn and leave the agent out). At the first start the app unpacks
the bundle, and each ABI's native agent from it, into
`~/Library/Application Support/Lantern/AndroidAgent/<version>/`, where `<version>` is a digest of
the bundle: a new Lantern brings a new folder and the old one is removed.

**From a terminal**, or a JVM host:

```bash
cd android
export ANDROID_SERIAL=emulator-5554                                   # or any device
./gradlew -q :host:agent --args="list"                                # debuggable apps
./gradlew -q :host:agent --args="relaunch dev.lantern.demo.nosdk"     # restart it with Lantern
./gradlew -q :host:agent --args="attach dev.lantern.demo.nosdk"       # or join it while it runs
```

Then open Lantern on the Mac or PC; the app shows up in the sidebar like any other.

A host links `:host` (plain JVM) and ships the bundle that `./gradlew :agent:agentBundle`
builds (`android/agent/build/agent/lantern-agent.apk`):

```kotlin
val launcher = AgentLauncher(Adb(), AgentBundle(File("lantern-agent.apk")))
launcher.debuggableApps(serial)                 // ["dev.lantern.demo.nosdk", …]
launcher.relaunch(serial, "dev.lantern.demo.nosdk")
launcher.attach(serial, "dev.lantern.demo.nosdk")
```

Every call blocks while adb runs. When the agent can't run in an app, the call throws an
`AgentException` whose message says why, in words a person can act on.

**Requirements**

- **Android 10 (API 29) or newer.** That release added `am start --attach-agent-bind`.
- **A debuggable app.** ART attaches agents only to debuggable apps, and `run-as`, which the
  install needs, works only for them. A build that reaches users is never debuggable.

## Relaunch or attach

| | Relaunch (`am start --attach-agent-bind`) | Attach (`am attach-agent`) |
|---|---|---|
| When Lantern starts | Just before `Application.onCreate`, as the SDK's startup initializer would | At once |
| OkHttp clients recorded | Every client the app builds | Only clients built after attaching |
| Logs | From the process start | From the process start: Logcat keeps them |
| Cost | The app restarts, so its in-memory state is lost | None |

**Relaunch is the default.** It sees the app from its first request. Attaching to an app that
already runs the agent changes nothing.

## The adb sequence

This is what `AgentLauncher` runs, for hosts that do it themselves (the Mac app, a script).
`$S` is the device serial, `$P` the package, `$ABI` the app's ABI.

```bash
# 1. Checks. `am` itself won't do them: given an app that isn't debuggable,
#    `am start --attach-agent-bind` starts it without the agent and says nothing.
adb -s $S shell getprop ro.build.version.sdk            # ≥ 29
adb -s $S shell dumpsys package $P                      # "Package [$P]" exists; pkgFlags has DEBUGGABLE;
                                                        # primaryCpuAbi=$ABI (null → getprop ro.product.cpu.abi)
adb -s $S shell cmd package resolve-activity --brief \
    -a android.intent.action.MAIN -c android.intent.category.LAUNCHER $P   # last line: $P/.MainActivity

# 2. Install, into the app's own code_cache, through /data/local/tmp and run-as.
unzip -p lantern-agent.apk lib/$ABI/liblantern_agent.so > liblantern_agent.so
adb -s $S push liblantern_agent.so /data/local/tmp/lantern-agent-$P/liblantern_agent.so
adb -s $S push lantern-agent.apk   /data/local/tmp/lantern-agent-$P/lantern-agent.apk
adb -s $S shell "run-as $P sh -c 'rm -rf code_cache/lantern && mkdir -p code_cache/lantern && \
    cp /data/local/tmp/lantern-agent-$P/liblantern_agent.so /data/local/tmp/lantern-agent-$P/lantern-agent.apk code_cache/lantern/ && \
    chmod 400 code_cache/lantern/liblantern_agent.so code_cache/lantern/lantern-agent.apk && pwd'"
                                                        # prints the data directory, $D
adb -s $S shell rm -rf /data/local/tmp/lantern-agent-$P

# 3a. Relaunch…
adb -s $S shell am start -S -W --attach-agent-bind \
    "'$D/code_cache/lantern/liblantern_agent.so=$D/code_cache/lantern/lantern-agent.apk'" -n $P/.MainActivity
# 3b. …or attach to the running process (pidof $P must print a pid).
adb -s $S shell am attach-agent $P "'$D/code_cache/lantern/liblantern_agent.so=$D/code_cache/lantern/lantern-agent.apk'"

# Listing debuggable apps: one loop on the device, not one adb call per app.
adb -s $S shell 'for p in $(pm list packages -3 | cut -d: -f2); do run-as $p true 2>/dev/null && echo $p; done; true'
```

The Mac app lists every app the user installed instead, each with whether it is debuggable and
running, so it can explain an app it can't start rather than leave it out:

```bash
adb -s $S shell 'for p in $(pm list packages -3 | cut -d: -f2); do d=-; run-as $p true 2>/dev/null && d=debuggable; \
    r=-; pidof $p >/dev/null && r=running; echo "$p $d $r"; done; true'
```

**Why the files go where they go**

- `code_cache/` is in the app's data directory. Both the app's linker namespace and its class
  loaders accept code from there; Android Studio puts its own agents there for the same reason.
- Android empties `code_cache/` when the app is updated, so a stale agent never outlives the
  build it was installed into.
- adb can't write into the data directory itself, so `run-as` (which runs as the app) copies
  the files in.
- The bundle ends up read-only, as Android 14 requires of code an app loads at runtime.

## How it works

```mermaid
sequenceDiagram
    participant Host as Host (AgentLauncher)
    participant ART as ART, in the app's process
    participant Native as liblantern_agent.so
    participant SDK as SDK code (from lantern-agent.apk)
    Host->>ART: am start --attach-agent-bind so=apk
    ART->>Native: Agent_OnAttach (before the app's code is loaded)
    Native->>ART: breakpoints: Instrumentation.callApplicationOnCreate, OkHttpClient(Builder)
    ART->>Native: callApplicationOnCreate(app) is about to run
    Native->>SDK: load the bundle (DelegateLastClassLoader, child of the app's)
    SDK->>SDK: embedded SDK? → stay off. Else Lantern.start(app)
    ART->>Native: OkHttpClient(builder) is about to run
    Native->>SDK: builder.addLantern()
```

**One copy of the SDK, not a fork.** The bundle is `:agent`'s APK: `:lantern` and its
libraries as dex, plus the native agent for each ABI. It is never installed. The agent's
Kotlin half, `LanternAgent`, adds nothing to the SDK: it calls the SDK's public API (`Lantern.start`
and `OkHttpClient.Builder.addLantern()`), the same lines an app with the SDK would contain.
So everything the SDK does, the agent does too, including its build guard: `Lantern.start`
refuses an app that isn't debuggable.

**Its own class loader.** The bundle is loaded with a `DelegateLastClassLoader` whose parent
is the app's class loader. Lookups go to the platform's classes first, then the bundle's, then
the app's. So an app that has its own Kotlin, coroutines or serialization (most apps do) keeps
its versions, and Lantern runs on the ones it was built and tested with. This is the isolation
`Inject/` gets on iOS by compiling the SDK under other module names. OkHttp is not in the
bundle, so it comes from the app, and the interceptor is added to the app's own clients.

Objects of the app's Kotlin library must not reach Lantern's, though. The two copies of a
class like `kotlin.Pair` are different classes. That is why the SDK's interceptor reads OkHttp
headers by index rather than iterating them.

**Hooks are breakpoints, not rewritten bytecode.**

- **Why breakpoints:** a JVMTI breakpoint changes nothing in the app's classes. In a
  debuggable app it costs no more than a debugger's breakpoint, and it fires only on the two
  methods hooked. Arguments are read at a method's first instruction, where ART still holds
  them in the method's last registers.
- **`Instrumentation.callApplicationOnCreate(Application)`** is public API. It runs once,
  right before `Application.onCreate`, with the Application already attached to its context.
  Lantern starts there.
- **`OkHttpClient(Builder)`** is the constructor every OkHttp client goes through: `OkHttpClient()`,
  `Builder.build()` and `newBuilder().build()` alike. Lantern's interceptor is added to the
  builder before the client copies the interceptor list. It goes last, after the app's own
  interceptors, as the SDK recommends.
  - The class is hooked when it is prepared, or at once if the app already loaded it (attach).
  - The class is found through JVMTI rather than JNI, so that hooking it doesn't initialize it
    early.

**Once per process.** ART may attach an agent more than once: `--attach-agent-bind` attaches
before binding the app, in the platform's linker namespace, and again while binding it, in the
app's namespace. Each attach can load a separate copy of the library, with its own statics.
The first copy marks the process (a Java system property, `dev.lantern.agent.attached`), and
later attaches do nothing.

**The embedded SDK wins.** If the app's class loader has the SDK's runtime class
(`dev.lantern.android.runtime.LanternRuntime`), the app was built with Lantern. The SDK then
starts by itself, with the app's own setup: registered DataStores and the clients given
`addLantern()`. The agent removes its hooks and logs:

> This app embeds the Lantern SDK, which starts by itself; Lantern's agent stays off.

`lantern-no-op` doesn't count, because it has no runtime to start.

**Nothing the agent does can crash the app.**

- Every call into Kotlin catches `Throwable` and logs it under the tag `Lantern`, which the
  logs inspector skips.
- The native side clears any exception before it returns to the app's frame.
- A bundle that can't be loaded, or a runtime without JVMTI, leaves the app running as if no
  agent had been attached.

## What is covered

| Inspector | Covered | Not covered |
|---|---|---|
| Preferences | Every `SharedPreferences` file, live, with editing; DataStore Preferences files, read-only | Editing a DataStore: that needs `Lantern.registerDataStore`, a line of app code (DataStore allows one instance per file) |
| Network | Every OkHttp 4 and 5 client, so also Retrofit, Ktor's OkHttp engine, Coil, Apollo and Glide's OkHttp integration; response mocks on those clients | See below |
| Logs | The app's whole Logcat from the process start: `android.util.Log`, native logging, `System.out` and `System.err`, Timber's `DebugTree` (as Logcat lines) | Call sites (`File.kt:42`): those come only from `Lantern.log` and `LanternTree` |
| Files | Everything, as with the SDK | — |
| Push | Everything, as with the SDK: status, delivered notifications, delivery through Firebase or as a notification | — |

**What network capture does not record**

- **`HttpURLConnection`** (and libraries on it, such as Volley's default stack). The SDK
  records it only through the wrapper `Lantern.track`, and an agent can't insert that wrapper
  safely.
  - The process-wide hook, `URL.setURLStreamHandlerFactory`, can be set only once. An app or
    library that sets it later (Cronet does) would then crash.
  - A wrapper is an `HttpURLConnection`. Apps routinely cast an `https` connection to
    `HttpsURLConnection`, and that cast would fail.
  - The platform handlers a factory must delegate to are hidden API.
- **OkHttp 3.** Its API lacks the companion objects the interceptor builds mock responses
  with. The agent leaves OkHttp 3 clients alone and logs why.
- **Other stacks:** Cronet, gRPC's own OkHttp fork, WebView, and native networking.
- **When relaunched:** requests made before `Application.onCreate`, by a content provider for
  example. Clients built that early are hooked, but Lantern isn't running yet. Their later
  requests are recorded.
- **When attached:** clients the app built before the agent arrived.

## Limitations

- **Android 10 or newer**, and only debuggable apps (see Requirements).
- **The current user only:** `run-as`, and so the install, works on the device's current
  user. Apps in a work profile or another user can't be inspected this way.
- **Performance:** breakpoint capability keeps the hooked methods interpreted. The bundle is
  loaded without ahead-of-time compilation, so Lantern's own code starts slower than with
  the SDK; the app's code is not affected.
- **Installed until the app is updated:** the agent stays in `code_cache/` but runs only
  when attached again. An app started from its icon runs without it.
- **No marker on the wire:** hosts see an app inspected through the agent exactly as one with
  the SDK. `AppInfo` doesn't say which, because the protocol has no field for it.
- **`--attach-agent-bind` behaviour:** the double attach was observed on API 36. The
  once-per-process mark makes the agent correct whether or not ART attaches twice.

## Tests

- **Device:** `ANDROID_SERIAL=… ./gradlew :host:deviceTest --tests '*AndroidAgentDeviceTest*'`
  installs Brew NoSDK in three builds:
  - **debug:** a relaunch with the agent completes the handshake. The host then receives the
    app's preferences (its launch count), its Logcat (the line from `Application.onCreate`) and
    the OkHttp request made by the client built in `onCreate`. Attaching to the running app
    also works, without restarting it.
  - **nonDebuggable:** refused with its reason.
  - **withSdk:** the SDK answers and the agent stays off.
- **Unit:**
  - `:agent`: the decision to run (embedded SDK, `lantern-no-op`, a failing class loader) and
    the OkHttp hook, against the real OkHttp.
  - `:host`: the adb sequence, every refusal, ABI selection and `dumpsys` parsing, against a
    scripted device.
