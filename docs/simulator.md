# Inspecting a Simulator app without the SDK

[← Lantern](../README.md)

In the Mac app, an app running in a Simulator shows in the sidebar under **In Simulator**:
click **Inspect**. Or click the Simulator button at the top left of the toolbar (or press ⇧⌘L), pick the app and **Relaunch with Lantern**. That's all: no package, no `start()`, nothing in your project changes. Any app you can run in an iOS Simulator works, debug or release build.

## How it works

Lantern ships the same SDK built as a Simulator library and relaunches the app with it inserted (`SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=… xcrun simctl launch`). The library starts Lantern before the app's `main`, so the first request is already captured. If the app embeds the SDK itself, the inserted copy stays off and the app's own configuration wins.

The inserted copy reaches **every** `URLSession` the app creates, its own, Alamofire's and Moya's included, so all of them are recorded and can be mocked. That bypasses certificate pinning done in a session delegate; untick **All sessions** in the sheet (or set `LANTERN_INTERCEPT_ALL_SESSIONS = 0`) to keep it, and only `URLSession.shared` is intercepted.

**Databases are read by the Mac.** A Simulator app's container is on the Mac's disk, so the Database tab reads its SQLite files there itself, with or without the SDK inside, and keeps them readable after the app quits or crashes.

## Keeping Xcode's debugger

Instead of relaunching, add the library to your scheme (Edit Scheme › Run › Arguments › Environment Variables). **Use from Xcode…** in the same sheet copies both lines:

```
DYLD_INSERT_LIBRARIES = ~/Library/Application Support/Lantern/libLanternInject.dylib   (spelled out with your home folder)
```

Every Run in a Simulator then has Lantern inside, debugger attached (Xcode appends its own libraries, such as the Main Thread Checker, to this variable). Lantern unpacks the library there at launch and keeps it in step with its own version. Keep it out of shared schemes, since the path is specific to your Mac. If the file isn't there, the app simply runs without it.
