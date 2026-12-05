# Lantern for agents (MCP)

Lantern runs a [Model Context Protocol](https://modelcontextprotocol.io) server, so an AI agent
(Claude Code, Claude Desktop, Cursor, anything that speaks MCP) can read everything Lantern sees in
a running iOS or Android app and do everything a user can do from the window: read and edit
defaults, search requests and logs, add response mocks, browse and delete files, send pushes, and
start apps built without the SDK with Lantern inside (Simulator apps, and debuggable Android apps).

This page is also the **contract** for the tools. Every Lantern host (the Mac app today, other
desktop hosts later) offers exactly these names, arguments and result shapes, whatever platform the
inspected app runs on.

- [Set up](#set-up)
- [How it works](#how-it-works)
- [Conventions](#conventions)
- [Tool catalog](#tool-catalog)
- [Implementing the catalog in another host](#implementing-the-catalog-in-another-host)

## Set up

Lantern must be running: the server lives in the app. The app bundle carries a small bridge,
`lantern-mcp`, which is what MCP clients start.

**Claude Code** (Help › *Copy MCP Setup Command for Claude Code* copies this with your app's path):

```bash
claude mcp add lantern -- /Applications/Lantern.app/Contents/MacOS/lantern-mcp
```

**Other clients** take the same path as a stdio server, e.g. Claude Desktop's
`claude_desktop_config.json` or Cursor's `mcp.json`:

```json
{
  "mcpServers": {
    "lantern": { "command": "/Applications/Lantern.app/Contents/MacOS/lantern-mcp" }
  }
}
```

Then ask the agent something like *"Which requests to /orders failed in Brew, and what did the
server answer?"* or *"Mock GET https://api.example.com/menu with a 503 and check how the app
handles it."*

| | |
|---|---|
| Lantern isn't open | The agent can still connect and list the tools; each call answers *"Lantern isn't running. Open Lantern.app…"*. The next call after you open it works. |
| Lantern quits mid-call | The call gets an error instead of hanging. |
| Several copies of Lantern | The first one serves; the others keep working without MCP, and their Help menu says why agents can't connect to them. |
| A custom socket path | Set `LANTERN_MCP_SOCKET` for both the app and the bridge (tests use this). |

Actions run **without a confirmation dialog** in Lantern. The window shows their effects as they
happen. MCP clients do ask before calling tools marked destructive, unless you allowed them.

## How it works

```mermaid
flowchart LR
    A[Agent<br/>Claude Code, …] -- "stdio<br/>JSON-RPC, one message per line" --> B[lantern-mcp<br/>bridge]
    B -- "Unix socket<br/>~/Library/Application Support/Lantern/mcp.sock (0600)" --> S
    subgraph Mac["Lantern.app"]
        S[MCPServer<br/>per connection] --> T[Tools<br/>LanternMCP] --> I["LanternInspector<br/>(Workspace, Session)"]
        W[SwiftUI window] --> I
    end
    I <-- "Lantern wire protocol" --> App[Inspected app]
```

- **One model, two front ends.** Tools reach the app through `LanternInspector` and
  `InspectedSession`, which the Mac app's `Workspace` and `Session` implement: the objects the window
  uses. A tool only translates arguments into a call on them and the answer into JSON; filtering
  (`TransactionQuery`, `LogQuery`), mock validation, push validation and every request to the app
  are the model's, shared with the window. The parts of that model below the UI (requests that
  wait for the app's answer, the mock rule store) are the `LanternHost` package target, so
  `swift test` covers them against an in-memory app.
- **No network port.** A TCP port on `127.0.0.1` can be reached by every local process and by any
  web page in a browser (DNS rebinding, `fetch` to localhost). The socket is a file only this user
  can open (mode `0600`), and the app also checks each connection's user id.
- **Why a bridge.** MCP clients start stdio servers as child processes; the state they need lives
  in the running app. The bridge relays lines both ways and, when the app is closed, answers by
  itself as described above.
- **Hand-written JSON-RPC.** A tools-only server needs `initialize`, `ping`, `tools/list`,
  `tools/call` and `notifications/cancelled` over newline-delimited JSON. That is about as much code
  as an adapter to the official Swift SDK's types would be, and the package stays free of
  dependencies. Protocol versions `2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05` are
  accepted; others are offered the newest.
- **Concurrency.** Each connection's server is an actor; tool calls run concurrently in their own
  tasks and hop to the main actor only to touch the model. Socket reads use dispatch sources and
  writes their own queue, so nothing blocks the main thread, and a cancelled call stops waiting for
  the app.

## Conventions

**Sessions.** A session is one launch of one app. Most tools take `session_id`; it may be omitted
when exactly one app is connected. A disconnected session stays readable (its requests and logs)
until Lantern drops it; tools that need the app (`defaults_*`, `files_*`, clearing) say so when it
isn't connected.

**Apps.** `app_id` is the bundle id on Apple platforms and the application id on Android. Mock
rules belong to an app, not a session; `mocks_*` take `app_id` or fall back to the session's app.

**Platforms.** `platform` is the app's system name in lower case without spaces: `ios`, `ipados`,
`macos`, `tvos`, `visionos`, `android`. The `simulator_*` tools start iOS Simulator apps with
Lantern inside; the `android_*` tools do the same for Android apps on devices and emulators. Every
other tool works the same for both platforms, in each platform's terms (Android's `long`, `float`
and `stringSet` values, Logcat lines, FCM push payloads).

**Results** are one JSON object, written compactly for a model:

- Every key is always present; a missing value is `null`, so the shape never depends on the data.
- Keys are `snake_case`. Ids are named as the tools that take them name them (`session_id`,
  `request_id`, `rule_id`).
- Dates are ISO 8601 in UTC with milliseconds: `2026-05-01T12:00:00.000Z`. Date arguments accept
  ISO 8601 with or without fractional seconds.
- Lists (`network_list`, `logs_query`) return the most recent `limit` matches, oldest first, with
  `total_matches` and `returned`.
- Anything that can be large is cut at a stated size, and the cut is stated. Byte content (bodies,
  files) is a *bytes object*:

  ```json
  { "encoding": "utf8", "content": "…", "size": 5120, "returned_bytes": 4096, "truncated": true }
  ```

  `encoding` is `utf8` when the bytes are text, else `base64`; `size` is the whole thing's size.
  `returned_bytes` counts the bytes `content` holds: when a cut text ends inside a multi-byte
  character, that partial character is left out and not counted.
  Log messages over 4000 characters end in `… [truncated: N more characters]`. A result over 1 MB
  is refused with a message asking for less.

**Errors.** Anything the model can fix or act on (a wrong argument, an app that isn't connected,
a file that doesn't exist, a rule that fails validation) is a tool result with `isError: true` and a
sentence saying what was wrong and what to do. Arguments are checked against the schema first:
unknown and missing arguments are errors, so a misspelt filter never silently matches everything.
Only an unknown tool name or malformed JSON-RPC is a protocol error.

**Annotations** say what a tool does, for clients deciding what to confirm: `readOnlyHint` for tools
that only read (asking the app for fresh state counts as reading), `destructiveHint` for tools that
delete or overwrite, `idempotentHint` when repeating a call changes nothing more. `openWorldHint` is
`false` throughout: everything stays on this computer.

## Tool catalog

| Tool | Does | Read-only | Destructive | Idempotent |
|---|---|:-:|:-:|:-:|
| [`list_sessions`](#list_sessions) | Apps Lantern sees | ✓ | | ✓ |
| [`get_overview`](#get_overview) | App, device, counts | ✓ | | ✓ |
| [`defaults_list`](#defaults_list) | Defaults suites | ✓ | | ✓ |
| [`defaults_get`](#defaults_get) | Read keys | ✓ | | ✓ |
| [`defaults_set`](#defaults_set) | Write a key | | ✓ | ✓ |
| [`defaults_remove`](#defaults_remove) | Remove a key | | ✓ | ✓ |
| [`network_list`](#network_list) | Search requests | ✓ | | ✓ |
| [`network_get`](#network_get) | One request in full | ✓ | | ✓ |
| [`network_clear`](#network_clear) | Delete recorded requests | | ✓ | ✓ |
| [`network_as_curl`](#network_as_curl) | Request as a curl command | ✓ | | ✓ |
| [`mocks_list`](#mocks_list) | An app's mock rules | ✓ | | ✓ |
| [`mocks_add`](#mocks_add) | Add a rule | | | |
| [`mocks_update`](#mocks_update) | Change a rule | | ✓ | ✓ |
| [`mocks_remove`](#mocks_remove) | Delete rules | | ✓ | ✓ |
| [`mocks_set_enabled`](#mocks_set_enabled) | Turn rules on or off | | | ✓ |
| [`logs_query`](#logs_query) | Search logs | ✓ | | ✓ |
| [`logs_clear`](#logs_clear) | Delete recorded logs | | ✓ | ✓ |
| [`files_list`](#files_list) | List a folder | ✓ | | ✓ |
| [`files_read`](#files_read) | Read a file | ✓ | | ✓ |
| [`files_delete`](#files_delete) | Delete a file or folder | | ✓ | ✓ |
| [`push_status`](#push_status) | Permission, Notification Center | ✓ | | ✓ |
| [`push_send`](#push_send) | Deliver a push | | | |
| [`push_clear_delivered`](#push_clear_delivered) | Empty Notification Center | | ✓ | ✓ |
| [`simulator_apps_list`](#simulator_apps_list) | Simulators and their apps | ✓ | | ✓ |
| [`simulator_relaunch_with_lantern`](#simulator_relaunch_with_lantern) | Relaunch a Simulator app with Lantern inside | | ✓ | |
| [`android_apps_list`](#android_apps_list) | Android devices and their apps | ✓ | | ✓ |
| [`android_relaunch_with_lantern`](#android_relaunch_with_lantern) | Start Lantern in an Android app | | ✓ | |

`session_id` (string, optional) is accepted by every tool except the `simulator_*` and `android_*`
ones and is not repeated in the tables below.

### Sessions

#### `list_sessions`

Connected apps first, then recent disconnected ones. No arguments.

```json
{ "sessions": [ {
    "session_id": "56C6C285-…", "state": "connected", "disconnect_reason": null,
    "app_name": "Brew", "app_id": "coffee.brew.ios", "app_version": "2.4.0",
    "platform": "ios", "system_version": "26.1", "device_name": "iPhone 17 Pro",
    "is_virtual_device": true, "virtual_device_id": "5A1B77C2-…", "adb_serial": null,
    "transport": "local", "is_demo": false,
    "launched_at": "2026-12-04T21:27:40.626Z", "connected_since": "2026-12-04T21:33:52.651Z" } ] }
```

`state`: `connecting`, `connected`, `disconnected`. `transport`: `local` (a Simulator, or an app on
this computer), `usb` (a cabled iOS device), `adb` (an Android device or emulator), `demo`.
`virtual_device_id` is the Simulator's UDID; `adb_serial` the Android device's serial (as
`android_apps_list` names it). Each is `null` for other apps.

#### `get_overview`

```json
{ "session": { …as in list_sessions… },
  "app_build": "318", "device_model": "iPhone18,1", "sdk_version": "0.4.1", "is_injected": false,
  "locale": "en_US", "time_zone": "America/Los_Angeles", "sandbox_path": "…",
  "inspectors": ["defaults", "network", "logs", "files", "push"], "capabilities": ["network.mocks"],
  "counts": { "requests": 16, "failed_requests": 2, "pending_requests": 1, "log_entries": 20,
              "error_log_entries": 3, "mock_rules": 0, "enabled_mock_rules": 0 } }
```

`is_injected`: Lantern was inserted into an app built without the SDK.

### Defaults

Key-value preferences: `UserDefaults` on Apple platforms, `SharedPreferences` on Android. A *suite*
is a named store (an App Group, a preferences file); an omitted or `null` suite is the app's
standard one. Values are typed:

```json
{ "type": "string" | "integer" | "double" | "bool" | "date" | "data" | "array" | "dictionary"
        | "long" | "float" | "stringSet", "value": … }
```

Dates are ISO 8601 text, data is base64 text, arrays and dictionaries are plain JSON whose members
are typed by their JSON type (string, integer, double, bool). A `double` that happens to be whole
may be written without a decimal point (`1`); `type` keeps it a double.

`long`, `float` and `stringSet` are Android's `Long`, `Float` and `Set<String>` (a JSON array of
strings). Each platform stores its own kinds: Apple apps every kind but these three, Android apps
`string`, `integer` (32-bit), `long`, `float`, `double`, `bool` and `stringSet`. On Android the
standard suite is `<package>_preferences`, a named suite is another `SharedPreferences` file, and
`datastore/<name>` is a DataStore; a DataStore the app didn't register with
`Lantern.registerDataStore` is read-only. A write the app can't carry out (an integer over 32 bits,
a `date` on Android, a read-only DataStore) is a tool error with the app's reason.

#### `defaults_list`

```json
{ "suites": [ { "suite": null, "is_standard": true, "keys": 18 },
              { "suite": "group.coffee.brew.shared", "is_standard": false, "keys": null } ] }
```

#### `defaults_get`

| Argument | Type | |
|---|---|---|
| `suite` | string | Omit for the standard suite. |
| `key` | string | One key. Omit for all. |
| `prefix` | string | Only keys starting with this (when `key` is omitted). |

One key: `{ "suite": null, "key": "onboarded", "value": { "type": "bool", "value": true } }`.
All keys (at most 500): `{ "suite": null, "total_keys": 18, "truncated": false, "entries": [ { "key": …, "value": {…} } ] }`.

#### `defaults_set`

| Argument | Type | |
|---|---|---|
| `key` | string, required | |
| `value` | typed value, required | `{"type": "bool", "value": true}` |
| `suite` | string | |

Returns the key and value once the app reports it stored: `{ "suite": null, "key": …, "value": {…} }`.
The app's report confirms the write when it holds the same value at the wire's resolution: dates
travel in milliseconds, so a date is compared to the millisecond, and a value read with
`defaults_get` can be written back as it is. Writing the value the key already holds changes
nothing and returns at once.

#### `defaults_remove`

`key` (required), `suite`. Returns `{ "suite": null, "key": "onboarded", "removed": true }`;
`removed` is `false` when the key wasn't set.

### Network

#### `network_list`

| Argument | Type | |
|---|---|---|
| `method` | string | Exact method, case-insensitive. |
| `status_min`, `status_max` | integer 100–599 | Status range; requests without a status don't match. |
| `outcome` | `failed` \| `pending` | `failed`: transport errors and 4xx/5xx. |
| `host` | string | Host contains this. |
| `text` | string | URL or GraphQL operation name contains this. |
| `since` | ISO 8601 | Started at or after. |
| `limit` | integer 1–500 | Default 50. |

```json
{ "total_matches": 2, "returned": 2, "requests": [ {
    "request_id": "B47207D4-…", "started_at": "…", "method": "POST",
    "url": "https://graph.brew.coffee/graphql", "state": "completed", "status": 200,
    "duration_ms": 211, "response_bytes": 36, "error": null, "redirected_to": null,
    "mock_rule_id": null, "graphql_operation": "AddFavorite" } ] }
```

`state`: `pending`, `completed`, `failed`. `mock_rule_id` names the rule that answered instead of the
network. `redirected_to` is set on a followed 3xx (the next hop is its own request).

#### `network_get`

`request_id` (required), `max_body_bytes` (0–1 048 576, default 16 384, per body). The summary
fields plus:

```json
{ "request_headers": [ { "name": "Accept", "value": "application/json" } ],
  "request_body": null,
  "response_headers": [ … ],
  "response_body": { "encoding": "utf8", "content": "{…}", "size": 5120, "returned_bytes": 4096,
                     "truncated": true, "content_type": "application/json", "recorded_partially": false } }
```

`recorded_partially`: the app itself kept only the start of the body (its `maximumBodySize`).
Headers the SDK redacts read `<redacted by Lantern>`.

#### `network_clear`

Deletes every recorded request in the app and in Lantern. `{ "cleared": true }`.

#### `network_as_curl`

`request_id` (required). `{ "request_id": …, "curl": "curl \\\n  -X 'POST' \\\n  'https://…' …" }`.
Every argument is single-quoted for a POSIX shell; binary bodies are left out.

### Mocks

A rule answers matching requests inside the app instead of the network. Rules belong to an app
(`app_id`), apply to every launch while Lantern is connected, and are tried in order: the first
enabled match wins.

A rule as returned:

```json
{ "rule_id": "…", "enabled": true, "name": "Menu down", "method": "GET",
  "url_pattern": "https://api.example.com/menu*", "status": 503,
  "headers": [ { "name": "Retry-After", "value": "5" } ],
  "body": { "encoding": "utf8", "content": "{\"error\":\"down\"}", "size": 16, "returned_bytes": 16, "truncated": false },
  "delay_seconds": 1.5 }
```

Rule fields as arguments (for `mocks_add` and `mocks_update`):

| Argument | Type | |
|---|---|---|
| `url_pattern` | string | `*` matches any run of characters. Without `?` the query string is ignored. Case-insensitive. Required for `mocks_add`. |
| `method` | string or `null` | `null` or omitted: any method. |
| `status` | integer 100–599 | Default 200. |
| `headers` | `[{name, value}]` | A JSON body without `Content-Type` gets `application/json`. |
| `body` / `body_base64` | string | One of the two. |
| `delay_seconds` | number 0–60 | |
| `enabled` | boolean | Default true. |
| `name` | string | Label in Lantern's list. |

Every mock tool also takes `app_id`; without it, the app of `session_id` (or of the only connected
app) is used. Results carry `app_id`.

#### `mocks_list`

`{ "app_id": "coffee.brew.ios", "rules": [ … ] }`. Bodies over 16 KB are cut.

#### `mocks_add`

Adds at the end of the list and sends the list to the app's connected sessions.
`{ "app_id": …, "rule": { … } }`. Validated as Lantern's editor validates; a failure is a tool error
saying why.

#### `mocks_update`

`rule_id` (required) and any rule fields; the others stay. The rule keeps its place.
`{ "app_id": …, "rule": { … } }`.

#### `mocks_remove`

`rule_ids` (required, array). `{ "app_id": …, "removed": [ids], "not_found": [ids] }`.

#### `mocks_set_enabled`

`enabled` (required), and `rule_ids` or `all_rules: true`. `{ "app_id": …, "rules": [ … ] }`.
All or nothing: if one of the rules fails validation (one saved by an older Lantern, say), the
error names it and no rule is changed.

### Logs

#### `logs_query`

| Argument | Type | |
|---|---|---|
| `min_level` | `debug` \| `info` \| `notice` \| `warning` \| `error` \| `fault` | This level and above. |
| `category` | string | Exact category. |
| `origin` | `lantern` \| `system` \| `stdout` | `lantern`: the SDK's log call (and its Timber tree on Android). `system`: os_log / NSLog on Apple, Logcat on Android. `stdout`: print, System.out, stdout and stderr. |
| `text` | string | Message or category contains this. |
| `since` | ISO 8601 | |
| `limit` | integer 1–1000 | Default 100. |

```json
{ "total_matches": 3, "returned": 3, "entries": [ {
    "id": "…", "time": "…", "level": "error", "origin": "lantern", "subsystem": "coffee.brew.ios",
    "category": "Checkout", "message": "Payment declined", "location": "CheckoutView.swift:42" } ] }
```

#### `logs_clear`

`{ "cleared": true }`.

### Files

Paths are relative to the app's sandbox root; `""` is the root. Shared containers (App Groups)
appear at the root as `@group.id` folders. On Android the root is the app's data directory, and
its other storage appears there as `@external`, `@media` and `@device-protected` while it exists.
The app refuses paths that resolve outside these.

#### `files_list`

`path` (default `""`). At most 1000 items, folders first.

```json
{ "path": "Documents", "total_items": 3, "truncated": false, "items": [ {
    "name": "notes.txt", "path": "Documents/notes.txt", "is_directory": false, "is_symbolic_link": false,
    "size": 55, "child_count": null, "modified": "…" } ] }
```

`size` is `null` for folders; `child_count` is `null` for files.

#### `files_read`

`path` (required), `max_bytes` (1–1 048 576, default 65 536), `encoding` (`auto` or `base64`).
A bytes object plus `path`. The app reads at most the first 8 MB of a file.

#### `files_delete`

`path` (required; not the root). Deletes a file or a whole folder; a symbolic link is removed, not
its target. `{ "deleted": "Documents/notes.txt" }`.

### Push

#### `push_status`

Asks the app when it is connected (`is_live: true`), else returns the last state it reported.

```json
{ "authorization": "authorized", "alerts_enabled": true, "badges_enabled": true, "sounds_enabled": true,
  "registered_for_remote_notifications": true, "notification_permission": null, "can_send": true,
  "is_live": true, "delivered_count": 1, "delivered": [ {
    "id": "…", "date": "…", "title": "Your order is ready", "subtitle": "", "body": "…",
    "category": "", "thread_id": "", "channel_id": null, "is_remote": true, "user_info": { "aps": { … } } } ] }
```

`authorization`: `notDetermined`, `denied`, `authorized`, `provisional`, `ephemeral`, `unknown`.
At most 50 notifications, newest first. Android apps also report `notification_permission`
(`notRequired` below Android 13, `granted`, `deniedCanAskAgain`, `notGranted`) and each
notification's `channel_id`; both are `null` for Apple apps.

#### `push_send`

`payload` (required): a JSON object or JSON text in the app's platform format, checked like
Lantern's editor checks it, and delivered through the platform's real path:

- **iOS Simulator apps:** APNs JSON with an `aps` dictionary, sent with `simctl push`, so banners,
  `willPresent`, `didReceive` and launching a terminated app all happen.
- **Android apps** (connected): an FCM v1 message such as
  `{"notification": {"title": "Hi"}, "data": {"orderId": "42"}}`, checked with FCM's rules. The
  app delivers it itself: to its `FirebaseMessagingService` when it has Firebase, else as a
  notification built the way Firebase builds one.

Apps on a physical iOS device can't receive pushes from Lantern (that needs APNs).
`{ "delivered": true, "detail": "Handed to BrewMessagingService", "payload_bytes": 53 }`; `detail`
is what the app did with it when it says (Android), else `null`.

#### `push_clear_delivered`

Empties the app's Notification Center; returns the new status as `push_status` does.

### Starting apps with Lantern

#### `simulator_apps_list`

No arguments.

```json
{ "simulators": [ { "simulator_id": "5A1B77C2-…", "name": "iPhone 17 Pro", "system": "iOS 26.1",
    "apps": [ { "app_id": "coffee.brew.ios", "name": "Brew", "live_session_id": "56C6C285-…" } ] } ] }
```

#### `simulator_relaunch_with_lantern`

`app_id` (required), `simulator_id` (optional when exactly one is running). Quits the app and
launches it again with Lantern inserted, so an app without the SDK can be inspected. Unsaved state
in the running app is lost and a debugger attached to it is detached.

```json
{ "app_id": "coffee.brew.ios", "simulator_id": "5A1B77C2-…", "session": { …as in list_sessions… }, "note": null }
```

`session` is `null` (with a `note`) if the app hasn't connected within a few seconds.

#### `android_apps_list`

No arguments. The devices and emulators adb reaches, and the apps the user installed on each
(system apps are left out). Apps that aren't debuggable are listed too: Lantern's agent can't run
in them, and `debuggable: false` says why an app can't be started.

```json
{ "devices": [ { "serial": "emulator-5554", "name": "sdk gphone64 arm64", "system": "Android 16 (API 36)",
    "is_emulator": true, "apps": [ { "app_id": "dev.lantern.demo.nosdk", "debuggable": true,
    "running": true, "live_session_id": null } ] } ] }
```

#### `android_relaunch_with_lantern`

`app_id` (required), `serial` (optional when exactly one device is connected), `mode`: `relaunch`
(default) or `attach`. Starts Lantern's agent in a debuggable app built without the SDK
([android-no-sdk.md](android-no-sdk.md)): `relaunch` restarts the app with the agent bound, so it
sees every request from the first one (the app's in-memory state is lost); `attach` joins the
running app without a restart, but OkHttp clients it built before aren't recorded. Needs Android
10 or newer. An app that isn't debuggable, isn't installed or has no launcher activity is a tool
error with the reason; nothing is copied to the device before every check passes.

```json
{ "app_id": "dev.lantern.demo.nosdk", "serial": "emulator-5554", "mode": "relaunch",
  "session": { …as in list_sessions… }, "note": null }
```

`session` is `null` (with a `note`) if the app hasn't connected within a few seconds. An app that
embeds the SDK keeps it (the agent stays off), so `attach` to one that is already connected
returns no new session.

## Implementing the catalog in another host

A host other than the Mac app (for example a Windows app inspecting Android apps) implements the
same contract:

1. **Same tools.** The names, arguments, result keys and annotations above, unchanged. Tools that
   don't apply on a host still exist and say why: a host without iOS Simulators (Windows) answers
   `simulator_apps_list` with an empty list and `simulator_relaunch_with_lantern` with a tool error
   that points to `android_relaunch_with_lantern`; `push_send` for a physical iOS device is a tool
   error.
2. **Same conventions.** Keys always present, ISO 8601 UTC dates, bytes objects, `total_matches` /
   `returned`, schema-checked arguments, tool errors for anything the model can act on.
3. **A local, per-user transport.** On Windows, a named pipe whose ACL grants only the current user,
   never a TCP port. Ship a stdio bridge next to the app that relays to it and answers on its own
   when the app is closed, as `lantern-mcp` does.
4. **One model.** Tools call the host's own session model, the one its UI uses, through a narrow
   interface like `LanternInspector` / `InspectedSession`.

The Swift implementation is in `Sources/LanternMCP` (protocol, tools, transport) and
`Apps/Mac/MCP` (the adapter); `Tests/LanternMCPTests` pins the catalog and its behaviour.
