# The app channel

[← The Lantern wire protocol](../README.md)

| Direction | Message | JSON |
|---|---|---|
| host | `hello(hostName, protocolVersion)` | `{"hello":{"hostName":"Ivan’s MacBook Pro","protocolVersion":2}}` |
| device | `hello(AppInfo)` | `{"hello":{"_0":{…AppInfo…}}}` |
| device | `incompatible(Incompatibility)` | `{"incompatible":{"_0":{"appName":"Brew","appProtocolVersion":1,"bundleID":"coffee.brew.ios","hostProtocolVersion":2,"sdkVersion":"0.3.0"}}}` |

**`AppInfo`** — who the app is. Sent in `hello`; a host MAY receive it again on the same
connection (it replaces the previous one when `sessionID` matches).

| Field | Type | | Meaning |
|---|---|---|---|
| `sessionID` | UUID | required | Unique per app process; stable across reconnects. |
| `appName` | string | required | Display name. |
| `bundleID` | string | required | Bundle identifier. |
| `appVersion` | string | required | `CFBundleShortVersionString`. `"—"` if unknown. |
| `buildNumber` | string | required | `CFBundleVersion`. |
| `deviceName` | string | required | The device's user-visible name. |
| `deviceModel` | string | required | Machine identifier (`iPhone18,1`). |
| `systemName` | string | required | `iOS`, `macOS`, … |
| `systemVersion` | string | required | For display, e.g. `"26.1"`. |
| `isSimulator` | bool | required | Running in the iOS Simulator. |
| `launchDate` | date | required | When the process started. |
| `sandboxPath` | string | required | Absolute path of the files root `""` ([files](files.md)) on the device. |
| `sdkVersion` | string | required | The SDK's semantic version. |
| `protocolVersion` | int | required | `2`. |
| `plugins` | [string] | required | Enabled plugins. A host hides tools for plugins not listed. |
| `icon` | data | optional | PNG of the app icon. |
| `simulatorUDID` | string | optional | The iOS Simulator's UDID, for `simctl`. |
| `locale` | string | optional | `Locale.current.identifier`, e.g. `uk_UA`. |
| `timeZone` | string | optional | IANA identifier, e.g. `Europe/Kyiv`. |
| `isInjected` | bool | optional | `true` for the SDK-free Simulator library. |
| `capabilities` | [string] | optional | See [Capabilities](../capabilities.md). |
Fixtures: `app.device.hello.ios` and `.minimal` (required fields only).
