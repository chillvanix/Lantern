# The Lantern wire protocol

**Version 2** · the contract between an inspected app and the host that inspects it

Lantern has two sides. The **app** (the *device* side) runs an SDK — the Swift package or the
SDK-free Simulator library — and answers questions about itself. The **host** — the Mac app —
finds apps, connects to them and shows what they say. This document specifies everything that travels between the two, precisely enough to
write either side in any language without reading the Swift sources.

The normative companion to this document is the set of **golden fixtures** in
[`Tests/Fixtures/protocol`](../Tests/Fixtures/protocol): one JSON file per message variant,
framed binary samples, and frames that must be rejected. Where this document and a fixture
disagree, the fixture is right and this document has a bug. See [Conformance](#11-conformance).

The key words MUST, SHOULD and MAY are used as in RFC 2119.

## Contents

1. [Overview](#1-overview)
2. [Discovery and transport](#2-discovery-and-transport)
3. [Framing](#3-framing)
4. [Message encoding](#4-message-encoding)
5. [Typed values (`PlistValue`)](#5-typed-values-plistvalue)
6. [Handshake and versions](#6-handshake-and-versions)
7. [Channels](#7-channels) — [app](#71-app) · [defaults](#72-defaults) · [network](#73-network) · [logs](#74-logs) · [files](#75-files) · [push](#76-push)
8. [Capabilities](#8-capabilities)
9. [Limits](#9-limits)
10. [Security](#10-security)
11. [Conformance](#11-conformance)
12. [History](#12-history)

---

## 1. Overview

```
  host (Mac app)                                     app (SDK inside it)
  ──────────────                                     ───────────────────
  finds the app (§2) ──────── TCP / tunnel ────────▶ listens on loopback
  hello(hostName, protocolVersion)  ───────────────▶
                                    ◀─────────────── hello(AppInfo)
                                    ◀─────────────── initial state of every plugin
  commands (fetch, set, list, …)    ───────────────▶
                                    ◀─────────────── replies and live updates
```

- One connection carries one host's session with one app process. An app accepts any number
  of hosts at once; each gets the same live updates.
- All traffic is **frames** (§3). A frame names a **plugin** — `app`, `defaults`, `network`,
  `logs`, `files`, `push` — and carries one JSON message of that plugin's **channel** (§7).
- Each channel has two message types: **host messages** (host → app) and **device messages**
  (app → host).
- The app never starts a conversation: it says nothing until a host has introduced itself.

## 2. Discovery and transport

The connection is a reliable, ordered byte stream. How a host reaches the app depends on where
the app runs. In every case the app listens only where nothing on a network can reach it, and
needs no network or local-network permission.

### 2.1 Simulators and Mac apps: loopback ports

The app listens on TCP `127.0.0.1`, on the **first free port of 47210–47229**. iOS Simulators
share the Mac's loopback interface, so up to 20 apps (in any number of Simulators, plus Mac apps
using the SDK) can listen at once.

The host probes every port in the range about every 1.5 seconds with a plain `connect()`, and
opens a real connection only where something listens. A probe that connects and closes is
harmless: the app drops a connection that sends no hello within 3 seconds (§6).

| TCP option (both sides SHOULD set) | Value | Why |
|---|---|---|
| `TCP_NODELAY` | on | Messages are small and interactive. |
| Keep-alive | idle 5 s, interval 2 s, 3 probes | The host notices a killed app within seconds. |

If the app's listener fails (iOS tears listeners down while an app is suspended), the app binds
again every 2 seconds, again on the first free port.

### 2.2 iOS devices over USB: usbmuxd

A cabled iPhone's loopback interface is reachable through **usbmuxd**, the daemon Xcode and
Finder use. The host talks to it over `/var/run/usbmuxd`, a Unix socket.

usbmuxd messages have a 16-byte little-endian header followed by an XML property list:

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | total length, header included |
| 4 | 4 | version: `1` (plist) |
| 8 | 4 | message type: `8` (plist) |
| 12 | 4 | tag, echoed in the reply |

Every request dictionary carries `MessageType`, `ClientVersionString` and `ProgName`.

- **`ListDevices`** → `DeviceList`: an array of `{DeviceID, Properties: {SerialNumber,
  ConnectionType}}`. Only devices whose `ConnectionType` is `USB` can reach a loopback port;
  `Network` (Wi-Fi sync) devices can't.
- **`Connect`** with `DeviceID` and `PortNumber` — the port **in network byte order**, i.e.
  `htons(port)` stored as an integer. The reply's `Number` is `0` on success; from then on the
  same socket is a raw byte tunnel to that port on the device, and the Lantern protocol starts
  (§3, §6). Any other number means nothing listens there.

The host probes the same 47210–47229 range on each USB device with `Connect` requests.

### 2.3 Which host speaks to which app

A host may find the same app process twice (for example through two probes racing). The app's
`AppInfo.sessionID` (§7.1) is unique per process; a host keeps the first connection for a
session and closes the other.

## 3. Framing

Both directions use the same length-prefixed frames:

```
┌───────────────────┬─────────────┬──────────────────┬──────────────────────┐
│ length            │ id length   │ plugin id        │ body                 │
│ UInt32 big-endian │ UInt8 (n)   │ n bytes, UTF-8   │ length − 1 − n bytes │
└───────────────────┴─────────────┴──────────────────┴──────────────────────┘
  4 bytes            ╰──────────────── payload: `length` bytes ───────────────╯
```

- `length` counts the payload only (the 4-byte header is not included). It MUST be at least 1.
- The plugin id is 0–255 bytes of UTF-8; senders truncate longer ids (no plugin has one).
- The body is one JSON document (§4), UTF-8, without a byte-order mark. Frames are not
  compressed, and the body is not terminated: its length follows from `length`.

A receiver MUST treat each of these as a protocol violation and **close the connection**:

| Condition | Fixture |
|---|---|
| `length` is 0 | `frames/invalid/zero-length.bin` |
| `length` is over the receiver's limit (§9): 64 MiB, or 1 MiB for an app reading a host's frames | `over-frame-limit.bin`, `over-host-message-limit.bin` |
| the id length points past the end of the payload | `id-overruns-payload.bin` |
| the plugin id is not valid UTF-8 | `id-not-utf8.bin` |

A sender MUST NOT send a frame the receiver is guaranteed to reject; it reports the problem
locally instead (the Mac app, for example, refuses to send mock rules over 1 MiB).

A frame with a **plugin id the receiver doesn't know** is valid; the receiver ignores it. A
body that doesn't decode as a message of the plugin's channel is dropped and logged, and the
connection stays open — except for the handshake (§6).

Writes from one sender are ordered: frames arrive in the order they were sent.

## 4. Message encoding

Bodies are JSON as produced by Swift's `JSONEncoder` for the models in
`Sources/LanternKit` (synthesized `Codable`), with the strategies in `WireCoding`. Key order
and whitespace are not significant; `/` MAY be escaped as `\/`.

### 4.1 Messages: one key per case

Every message is a JSON **object with exactly one key**: the name of the enum case. Its value
is an object holding the case's associated values:

| Swift case | JSON |
|---|---|
| no associated values: `case clear` | `{"clear":{}}` |
| labelled values: `case hello(hostName: String, protocolVersion: Int)` | `{"hello":{"hostName":"Ivan’s MacBook Pro","protocolVersion":2}}` |
| one unlabelled value: `case snapshot(DefaultsSnapshot)` | `{"snapshot":{"_0":{…}}}` |
| optional value that is `nil`: `case fetch(suite: String?)` | `{"fetch":{}}` |

Unlabelled values are keyed `_0`, `_1`, … by position. A decoder MUST reject an object with
more than one top-level key.

### 4.2 Structs and fields

- Structs are objects keyed by field name.
- An optional field that is absent is **omitted**. Decoders MUST also accept an explicit
  `null` for it, and MUST accept its absence even where the sender always sends it — that's
  how older peers stay readable.
- Decoders MUST ignore keys they don't know.
- A required field that is missing makes the message undecodable.

### 4.3 Scalar types

| Type | JSON | Notes |
|---|---|---|
| `String` | string | Any Unicode, including `\u0000`. |
| `Bool` | `true` / `false` | Never `0`/`1`. |
| `Int`, `Int64` | number, no fraction | 64-bit signed. Decoders MUST NOT read integers through a binary double: `9007199254740993` must survive. |
| `Double` | number | Shortest round-trip form (`0.1`, not `0.1000000015`). Integral values MAY be written as `3` or `3.0`. |
| non-finite `Double` | `"NaN"`, `"+Infinity"`, `"-Infinity"` | These three strings, only where a decimal is expected. |
| `Date` | number | **Milliseconds since 1970-01-01T00:00:00Z.** Senders SHOULD write whole milliseconds; decoders MUST accept a fraction. |
| `TimeInterval` (durations, delays) | number | Seconds, fraction allowed. |
| `Data` | string | Standard base64 (RFC 4648 §4) with `=` padding, no line breaks. |
| `UUID` | string | Canonical `8-4-4-4-12` hex. Senders write **uppercase**; decoders MUST accept either case. |
| String enums (`HTTPTransaction.State`, `LogEntry.Origin`, …) | string | The case name, e.g. `"osLog"`. |
| `LogLevel` | number | `0` debug, `1` info, `2` notice, `3` warning, `4` error, `5` fault. |
| `PluginID` | string | Open-ended: unknown values are valid and must be tolerated. |

## 5. Typed values (`PlistValue`)

User defaults are typed values that keep `Bool`, `Int` and `Double` apart (which
`NSNumber` and many JSON libraries blur). A value is an object with exactly two keys:

```json
{"type": "<kind>", "value": <value>}
```

| `type` | `value` |
|---|---|
| `string` | string |
| `integer` | integer (64-bit) |
| `double` | decimal or non-finite string |
| `bool` | `true`/`false` |
| `date` | ms since 1970 |
| `data` | base64 string |
| `array` | array of typed values |
| `dictionary` | object: key → typed value |

Containers nest: `{"type":"array","value":[{"type":"integer","value":2},{"type":"bool","value":false}]}`.
See `defaults.host.set.*.json` for one fixture per kind, and `defaults.device.snapshot.ios.json`
for nesting, `±Infinity`, `NaN`, `Int.max` and `5e-324`.

## 6. Handshake and versions

```
host → app   app: hello(hostName, protocolVersion)
app  → host  app: hello(AppInfo)                 versions equal
             then each plugin's initial state (§7)
app  → host  app: incompatible(Incompatibility)  versions differ — then the app closes
```

1. **The host speaks first.** As soon as the connection is up (for usbmuxd, after `Connect`
   succeeded), the host sends `app.hello(hostName, protocolVersion)`.
2. **The app stays silent until then.** Before a valid hello it sends nothing and ignores every
   other frame. A connection without a hello within **3 seconds** is closed. Port probes and
   stray local processes therefore never see a byte.
3. **Versions must be equal** while the protocol is below 1.0 (`Handshake.isCompatible`):
   - equal → the app replies `app.hello(AppInfo)`, then every enabled plugin sends its initial
     state (§7). The order between plugins is unspecified; within one plugin it is as listed.
   - different → the app replies `app.incompatible(Incompatibility)` and closes. The host shows
     `Incompatibility` (which side to update) and doesn't reconnect to that port while the
     app keeps listening there.
4. **The host checks too.** If an app replies `hello` with a different `protocolVersion` (an SDK
   that predates the check), the host treats it as incompatible and closes.
5. The host closes a connection that sends no hello within **5 seconds**. Up to 64 frames that
   arrive before the hello are buffered and applied after it; more than that, and the host
   closes: whatever it is, it isn't a Lantern app.
6. **History before live updates.** Live updates that happen while a new host is receiving its
   initial state are held back and sent after it, in order — so an update can never be
   overwritten by an older history chunk.

**What never changes.** `app.hello` (both directions) and `app.incompatible` are how two
versions discover they disagree, so their shape is frozen: fields may be added as optional,
never removed, renamed or retyped. In particular `AppInfo.protocolVersion`, `appName`,
`bundleID` and `sdkVersion` and every field of `Incompatibility` stay as they are. That's why
fields added to `AppInfo` are optional on the wire even when every current app sends them.

**When the version changes.** Any change an older peer can't decode — a new enum case, a new
required field, a changed type — bumps `LanternService.protocolVersion`. A new optional field
or a new plugin doesn't: older peers ignore what they don't know. Behaviour that only newer
apps support is announced with a capability (§8) instead.

## 7. Channels

Each section lists the host messages, the device messages with their JSON shape, and what the
app sends when a host connects. The fixture for a message is
`<plugin>.<host|device>.<case>[.<variant>].json`.

### 7.1 app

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
| `sandboxPath` | string | required | Absolute path of the files root `""` (§7.5) on the device. |
| `sdkVersion` | string | required | The SDK's semantic version. |
| `protocolVersion` | int | required | `2`. |
| `plugins` | [string] | required | Enabled plugins. A host hides tools for plugins not listed. |
| `icon` | data | optional | PNG of the app icon. |
| `simulatorUDID` | string | optional | The iOS Simulator's UDID, for `simctl`. |
| `locale` | string | optional | `Locale.current.identifier`, e.g. `uk_UA`. |
| `timeZone` | string | optional | IANA identifier, e.g. `Europe/Kyiv`. |
| `isInjected` | bool | optional | `true` for the SDK-free Simulator library. |
| `capabilities` | [string] | optional | See §8. |
Fixtures: `app.device.hello.ios` and `.minimal` (required fields only).

### 7.2 defaults

User defaults. A **suite** is one store: absent (`nil`) means `UserDefaults.standard`, and
`"<name>"` means `UserDefaults(suiteName:)`, App Group suites among them.

| Direction | Message | JSON |
|---|---|---|
| host | `fetch(suite?)` | `{"fetch":{}}` · `{"fetch":{"suite":"group.coffee.brew"}}` |
| host | `set(key, value, suite?)` | `{"set":{"key":"discount","value":{"type":"double","value":0.15}}}` |
| host | `remove(key, suite?)` | `{"remove":{"key":"theme","suite":"group.coffee.brew"}}` |
| device | `snapshot(DefaultsSnapshot)` | `{"snapshot":{"_0":{"suite":"…","entries":[{"key":"…","value":{…}}],"availableSuites":["…"]}}}` |

- **On connect:** `snapshot` of the standard suite.
- **`fetch`** answers the requesting host with a snapshot of that suite, and from then on the app
  *watches* the suite: every change to it sends a fresh snapshot to every host.
- **`set` / `remove`** change one key. The resulting snapshot is the confirmation; there is no
  other reply (`UserDefaults` writes don't fail).
- **`snapshot`** is the whole suite, not a diff. `entries` are the app's own keys only (no
  global or registration domain), sorted by key. `availableSuites` lists every suite a host can
  fetch besides the standard one, sorted. Changes are coalesced: one snapshot at most every
  200 ms per suite.

### 7.3 network

| Direction | Message | JSON |
|---|---|---|
| host | `clear` | `{"clear":{}}` |
| host | `setMocks([MockRule])` | `{"setMocks":{"_0":[…]}}` |
| device | `history([HTTPTransaction])` | `{"history":{"_0":[…]}}` |
| device | `update([HTTPTransaction])` | `{"update":{"_0":[…]}}` |
| device | `cleared` | `{"cleared":{}}` |

- **On connect:** everything recorded so far as `history(first chunk)` followed by
  `update(next chunk)` … Chunks keep each frame far below the limit: the app estimates a
  transaction at `(request body + response body bytes) × 4 / 3 + 2048` and fills a chunk up to
  8 MiB of estimate. A host merges `history` into what it has (after a reconnect the app's
  window may be shorter than the host's).
- **`update`** carries new or changed transactions. A host upserts them by `id`. A transaction
  is typically sent twice: `pending` when it starts, then `completed` or `failed`.
- **`clear`** empties the app's record; the app answers `cleared` to every host.
- **`setMocks`** replaces *this host's* mock rules. The host sends its rules on connect and on
  every change — only to apps listing the `network.mocks` capability. The app uses the rules of
  all connected hosts, in the order the hosts connected, and drops a host's rules when it
  disconnects. The app does not reply.

**`HTTPTransaction`**

| Field | Type | | Meaning |
|---|---|---|---|
| `id` | UUID | required | |
| `startDate` | date | required | |
| `url` | string | required | Absolute URL as sent, percent-encoding intact. |
| `method` | string | required | |
| `requestHeaders`, `responseHeaders` | [`HTTPHeader`] | required | In order; names may repeat. |
| `requestBody`, `responseBody` | `HTTPBody` | optional | |
| `state` | string | required | `pending`, `completed`, `failed`. |
| `statusCode` | int | optional | |
| `errorDescription` | string | optional | Why it failed. |
| `duration` | seconds | optional | Set once finished. |
| `redirectedTo` | string | optional | On a 3xx the app followed: where the next hop went (that hop is its own transaction). |
| `mockRuleID` | UUID | optional | The rule that answered instead of the network. |

**`HTTPHeader`** `{"name","value"}`. A header the app redacts carries the value
`"<redacted by Lantern>"`.

**`HTTPBody`** `{"data","totalSize","contentType"?}`: `data` is at most the app's capture limit
(1 MiB by default); `totalSize` is the full size, so `data.length < totalSize` means truncated.

**`MockRule`** — a canned response, like Charles's Map Local:

| Field | Type | Meaning |
|---|---|---|
| `id` | UUID | |
| `isEnabled` | bool | Disabled rules never match. |
| `name` | string | For the host's list; may be empty. |
| `method` | string, optional | Absent: any method. Compared case-insensitively. |
| `urlPattern` | string | See below. |
| `statusCode` | int | |
| `headers` | [`HTTPHeader`] | |
| `body` | data | |
| `delay` | seconds | Clamped by the app to 0…60; non-finite counts as 0. |

Matching: the first enabled rule in list order whose method and pattern match. The pattern is
compared with the request URL **case-insensitively**, after trimming the pattern's whitespace
and removing the URL's `#fragment`; `*` matches any run of characters (including none), and
every other character matches itself. If the pattern contains no `?`, the URL's query string is
ignored, so `…/todos` matches `…/todos?page=2`. An empty pattern matches nothing.

### 7.4 logs

| Direction | Message | JSON |
|---|---|---|
| host | `clear` | `{"clear":{}}` |
| device | `history([LogEntry])` | `{"history":{"_0":[…]}}` |
| device | `append([LogEntry])` | `{"append":{"_0":[…]}}` |
| device | `cleared` | `{"cleared":{}}` |

- **On connect:** the buffered entries (the newest 5,000) as `history(first chunk)` then
  `append(next chunk)` …, each chunk up to 2 MiB estimated at `message bytes + 256` per entry.
- **`append`** carries new entries in batches, oldest first.
- **`clear`** empties the buffer; the app answers `cleared` to every host.

**`LogEntry`** `{id, date, level, subsystem, category, message, origin, location?}` — `level` is
a number (§4.3), `location` is `File.swift:42` for SDK log calls. `origin` says where the SDK
picked the line up:

| `origin` | Source |
|---|---|
| `lantern` | The SDK's own `Lantern.log(…)`. |
| `osLog` | Apple's unified log: `os.Logger`, `OSLog`, `NSLog`. |
| `standardOutput` | stdout/stderr: `print()`, swift-log's default handler. |

Each line is delivered once, by the first of these that captures it.

### 7.5 files

Paths are **relative**, `/`-separated, without a leading `/`. `""` is the app's sandbox root
(`AppInfo.sandboxPath`). Further roots appear as top-level folders whose name starts with `@`:

| Root | Folder |
|---|---|
| `""` | the app's container (`NSHomeDirectory()`); a non-sandboxed Mac app's `Application Support/<bundle id>` |
| `@group.<id>` | an App Group's shared container |

A root that doesn't exist on the device is not listed.

| Direction | Message | JSON |
|---|---|---|
| host | `list(path)` | `{"list":{"path":"@group.coffee.brew/Library"}}` |
| host | `read(path)` | `{"read":{"path":"Documents/notes.txt"}}` |
| host | `readChunk(path, offset)` | `{"readChunk":{"offset":4194304,"path":"Library/Caches/intro.mp4"}}` |
| host | `delete(path)` | `{"delete":{"path":"tmp/upload.part"}}` |
| device | `listing(DirectoryListing)` | `{"listing":{"_0":{"path":"","items":[…]}}}` |
| device | `contents(FileContents)` | `{"contents":{"_0":{"path":"…","data":"…","totalSize":9437184}}}` |
| device | `chunk(FileChunk)` | `{"chunk":{"_0":{"path":"…","offset":4194304,"data":"…","totalSize":4194560}}}` |
| device | `failure(path, message)` | `{"failure":{"message":"That path is outside the app's sandbox.","path":"../../etc/passwd"}}` |

- **On connect:** `listing` of `""`. Every reply goes to the requesting host only.
- **`list`** → `listing`: directories first, then by name (localized, numeric-aware). At `""`
  the extra roots are appended as directories named and pathed `@…`.
- **`read`** → `contents` with the **first 8 MiB**, for previews.
- **`readChunk`** → `chunk` with up to **4 MiB** from `offset`. Downloads are host-paced: the
  host asks for `offset + data.length` after each chunk until `offset + data.length ≥
  totalSize` (or an empty chunk). Only one request is in flight, so a large download never
  floods the connection.
- **`delete`** removes a file or a directory with its contents, then replies `listing` of the
  parent. A symbolic link is removed itself, not its target. A root can't be deleted.
- **`failure`** answers any request that failed, with the requested path.

**`FileItem`** `{name, path, isDirectory, size, modified?, childCount?, isSymbolicLink?}`:
`size` in bytes (64-bit), `childCount` for directories, `isSymbolicLink` only when `true` (a
link is listed as itself and never as a directory).

Every path is resolved against its root and **must stay inside it** after resolving `..` and
symbolic links; anything else is a `failure`.

### 7.6 push

| Direction | Message | JSON |
|---|---|---|
| host | `refresh` | `{"refresh":{}}` |
| host | `clearDelivered` | `{"clearDelivered":{}}` |
| device | `status(PushStatus)` | `{"status":{"_0":{…}}}` |

- **On connect:** `status`.
- **`refresh`** → `status` to every host. **`clearDelivered`** removes the app's notifications
  from Notification Center, then → `status`.
The app never delivers a push itself. For an iOS Simulator app the host runs
`xcrun simctl push <udid> <bundle id> <payload.apns>`, which takes the real system path, and
only asks for `status` afterwards. A physical iOS device needs APNs, which Lantern doesn't
use.

**`PushStatus`**

| Field | Type | | Meaning |
|---|---|---|---|
| `authorization` | string | required | `notDetermined`, `denied`, `authorized`, `provisional`, `ephemeral`, `unknown` |
| `alertsEnabled`, `badgesEnabled`, `soundsEnabled` | bool | required | |
| `isRegisteredForRemoteNotifications` | bool | required | |
| `delivered` | [`DeliveredNotification`] | required | What is shown now, newest first, at most 50. |

**`DeliveredNotification`** `{id, date, title, subtitle, body, categoryIdentifier,
threadIdentifier, userInfoJSON?, isRemote}`. `userInfoJSON` is the notification's custom data as
JSON text (for a remote notification, the whole payload).

## 8. Capabilities

`AppInfo.capabilities` lists behaviour beyond the plugins themselves, so hosts can check before
offering it. Unknown capabilities are ignored.

| Capability | Meaning | Since |
|---|---|---|
| `network.mocks` | Applies `network.setMocks`. | SDK 0.4 |

## 9. Limits

| Limit | Value | Who enforces |
|---|---|---|
| Frame payload, either direction | 64 MiB (67,108,864 bytes) | receiver closes the connection |
| Frame payload, host → app | 1 MiB (1,048,576 bytes) | the app closes the connection; hosts don't send more (with ~1 KiB headroom) |
| Plugin id | 255 bytes UTF-8 | sender truncates |
| Hello timeout, app side | 3 s | app closes |
| Hello timeout, host side | 5 s | host closes |
| Frames buffered by a host before hello | 64 | host closes |
| Network history chunk | 8 MiB estimated | app |
| Recorded transactions | 1,000 and 64 MiB of bodies, oldest dropped first | app |
| Captured body per request/response | 1 MiB by default (configurable) | app; `HTTPBody.totalSize` keeps the real size |
| Log history chunk | 2 MiB estimated | app |
| Buffered log entries | 5,000, oldest dropped first | app |
| File preview (`read`) | 8 MiB | app |
| File chunk (`readChunk`) | 4 MiB | app |
| Delivered notifications in `status` | 50 newest | app |
| Mock rule delay | 0…60 s | app clamps |
| Defaults snapshot rate | one per suite per 200 ms | app coalesces |

## 10. Security

Lantern exposes an app's insides, so the SDKs only run in debug builds, and they only accept
connections that can come from the developer's own machine:

- The app listens on `127.0.0.1` only — reachable from the Mac running the Simulator, or
  through usbmuxd over a cable; never from the network.
- Hosts can't escape the files roots (§7.5), and an app limits what it accepts from a host to
  1 MiB per frame.
- The SDKs replace the values of configured headers before recording them (by default
  `Authorization`, `Proxy-Authorization`, `Cookie`, `Set-Cookie` and `X-API-Key`).

## 11. Conformance

The fixtures in [`Tests/Fixtures/protocol`](../Tests/Fixtures/protocol) are recorded from the
Swift models (`Tests/LanternKitTests/Protocol/ProtocolSamples*.swift`) and checked by
`ProtocolFixtureTests`. Another implementation conforms when, for every fixture:

1. **Decode → encode** gives a document *semantically equal* to the file: same keys, same
   types (`true` is not `1`), same values; integers compared exactly; an integer and a decimal
   equal when they denote the same number; key order, whitespace and `\/` ignored.
2. **Model → encode** gives that document too, for a model built from the same values.
3. Every `frames/<name>.bin` decodes to plugin `<plugin>` and a body semantically equal to
   `<name>.json`, and re-framing those exact body bytes reproduces the `.bin` file byte for byte.
4. Every `frames/invalid/*.bin` is rejected.

The fixture names follow `<plugin>.<host|device>.<case>[.<variant>].json`, so a test can find
the message type from the file name.

**Re-recording.** After a deliberate change to the wire, update the samples and run

```sh
LANTERN_RECORD_FIXTURES=1 swift test --filter ProtocolFixture
```

then review the diff: every changed line is a change the other implementations must make. A new
message case needs a sample and its name in `ProtocolFixtureTests.expectedCases`; the tests fail
until both exist, and until every `PlistValue` kind appears in a fixture.

## 12. History

| Version | SDK | Changes |
|---|---|---|
| 2 | 0.2 – 0.4 | The first published version. Later releases only added optional fields (`HTTPTransaction.redirectedTo`, `AppInfo.isInjected`, …) and `network.setMocks` behind the `network.mocks` capability, which older apps ignore. |
