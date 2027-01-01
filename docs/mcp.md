# Lantern for agents (MCP)

Lantern runs a [Model Context Protocol](https://modelcontextprotocol.io) server, so an AI agent
(Claude Code, Claude Desktop, Cursor, anything that speaks MCP) can read everything Lantern sees in
a running app and do everything a user can do from the window: read and edit defaults, search
requests and logs, add response mocks, browse and delete files, query SQLite databases, send pushes, relaunch Simulator
apps with Lantern inside.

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
claude mcp add --scope user lantern -- /Applications/Lantern.app/Contents/MacOS/lantern-mcp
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
  can open (mode `0600`), and the app also checks each connection's user id. Before touching the
  path the app takes an `flock` on `mcp.lock` next to it, so two copies starting together can't
  replace each other's socket; a stale socket from a crash is replaced, and a file at the path that
  isn't a socket is never deleted (MCP stays off and says why).
- **Why a bridge.** MCP clients start stdio servers as child processes; the state they need lives
  in the running app. The bridge relays lines both ways and, when the app is closed, answers by
  itself as described above. A client that writes its requests and closes stdin at once
  (`printf … | lantern-mcp`) still gets every answer: the bridge waits up to 30 seconds for the app,
  then writes out what it has before exiting.
- **Hand-written JSON-RPC.** A tools-only server needs `initialize`, `ping`, `tools/list`,
  `tools/call` and `notifications/cancelled` over newline-delimited JSON. That is about as much code
  as an adapter to the official Swift SDK's types would be, and the package stays free of
  dependencies. Protocol versions `2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05` are
  accepted; others are offered the newest. JSON-RPC batches (part of `2025-03-26`, dropped later)
  are served whatever the version: one array of answers, none for notifications. A request whose
  `id` is neither a string nor an integer is answered with an error under a `null` id; responses
  are never answered.
- **Concurrency.** Each connection's server is an actor; tool calls run concurrently in their own
  tasks and hop to the main actor only to touch the model. At most 32 calls run at once per
  connection; one more is refused with error `-32000` saying the server is busy. Socket reads use
  dispatch sources and writes their own queue, so nothing blocks the main thread, and a cancelled
  call stops waiting for the app.

## Conventions

**Sessions.** A session is one launch of one app. Most tools take `session_id` (`list_sessions`,
which lists them, and the `simulator_*` tools don't); it may be omitted
when exactly one app is connected. A disconnected session stays readable (its requests and logs)
until Lantern drops it; tools that need the app (`defaults_*`, `files_*`, clearing) say so when it
isn't connected.

**Apps.** `app_id` is the app's bundle id. Mock rules belong to an app, not a session; `mocks_*`
take `app_id` or fall back to the session's app.

**Platforms.** `platform` is the app's system name in lower case without spaces: `ios`, `ipados`,
`macos`, `tvos`, `visionos`. *Virtual device* means an iOS Simulator; the `simulator_*` tools
cover it.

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
  Log messages over `max_message_chars` and URLs over 500 characters in `network_list` end in
  `… [truncated: N more characters]`. A result over 1 MB
  is refused with a message asking for less. The size limits on arguments (`max_bytes`,
  `max_body_bytes`, …) keep a result under it, base64 included, and tools that change something
  return small results.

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
| [`database_list`](#database_list) | SQLite databases in the app | ✓ | | ✓ |
| [`database_schema`](#database_schema) | Tables, columns, row counts | ✓ | | ✓ |
| [`database_query`](#database_query) | Run a read-only SQL statement | ✓ | | ✓ |
| [`push_status`](#push_status) | Permission, Notification Center | ✓ | | ✓ |
| [`push_send`](#push_send) | Deliver a push | | | |
| [`push_clear_delivered`](#push_clear_delivered) | Empty Notification Center | | ✓ | ✓ |
| [`simulator_apps_list`](#simulator_apps_list) | Virtual devices and their apps | ✓ | | ✓ |
| [`simulator_relaunch_with_lantern`](#simulator_relaunch_with_lantern) | Relaunch an app with Lantern inside | | ✓ | |

`session_id` (string, optional) is accepted by every tool except `list_sessions` and the
`simulator_*` ones, and is not repeated in the tables below.

### Sessions

#### `list_sessions`

Connected apps first, then recent disconnected ones. No arguments.

```json
{ "sessions": [ {
    "session_id": "56C6C285-…", "state": "connected", "disconnect_reason": null,
    "app_name": "Brew", "app_id": "coffee.brew.ios", "app_version": "2.4.0",
    "platform": "ios", "system_version": "26.1", "device_name": "iPhone 17 Pro",
    "is_virtual_device": true, "virtual_device_id": "5A1B77C2-…",
    "transport": "local", "is_demo": false,
    "launched_at": "2026-12-04T21:27:40.626Z", "connected_since": "2026-12-04T21:33:52.651Z" } ] }
```

`state`: `connecting`, `connected`, `disconnected`. `transport`: `local` (a Simulator or emulator, or
an app on this computer), `usb`, `demo`.

#### `get_overview`

```json
{ "session": { …as in list_sessions… },
  "app_build": "318", "device_model": "iPhone18,1", "sdk_version": "0.5.0", "is_injected": false,
  "locale": "en_US", "time_zone": "America/Los_Angeles", "sandbox_path": "…",
  "inspectors": ["defaults", "network", "logs", "files", "push"], "capabilities": ["network.mocks"],
  "counts": { "requests": 16, "failed_requests": 2, "pending_requests": 1, "log_entries": 20,
              "error_log_entries": 3, "mock_rules": 0, "enabled_mock_rules": 0 } }
```

`is_injected`: Lantern was inserted into an app built without the SDK.

### Defaults

Key-value preferences: the app's `UserDefaults`. A *suite* is a named store (an App Group); an
omitted or `null` suite is the app's standard one. Values are typed:

```json
{ "type": "string" | "integer" | "double" | "bool" | "date" | "data" | "array" | "dictionary", "value": … }
```

Dates are ISO 8601 text and data is base64 text. The members of an array or dictionary are typed
values too, at every level, so a date, data or a whole double inside a dictionary keeps its type
both ways:

```json
{ "type": "dictionary", "value": {
    "seen": { "type": "date", "value": "2026-05-01T12:00:00.250Z" },
    "ratio": { "type": "double", "value": 1 },
    "tags": { "type": "array", "value": [ { "type": "string", "value": "new" } ] } } }
```

A `double` that happens to be whole may be written without a decimal point (`1`); `type` keeps it a
double. NaN and infinities, which JSON numbers can't hold, are the strings `"NaN"`, `"+Infinity"`
and `"-Infinity"`, both ways.

A string or data value longer than `max_value_bytes` (and, across one answer, the values past
384 KB in all) is cut, and says so the way a bytes object does: `value` holds the start, and the
value carries `size` (its whole length in bytes), `returned_bytes` and `"truncated": true`.

```json
{ "type": "data", "value": "AAAA…", "size": 40960, "returned_bytes": 16384, "truncated": true }
```

Each answer's `value_truncated` says whether anything in that key's value was cut. `defaults_set`
refuses a value marked `"truncated": true`, so a cut value isn't written back by mistake.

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
| `max_value_bytes` | integer 0–262 144 | Longest string or data value returned. Default 16 384. |
| `max_total_bytes` | integer 1024–786 432 | Longest answer (JSON) when `key` is omitted. Default 40 960. |

One key: `{ "suite": null, "key": "onboarded", "value": { "type": "bool", "value": true }, "value_truncated": false }`.
All keys (at most 500): `{ "suite": null, "total_keys": 18, "truncated": false, "entries": [ { "key": …, "value": {…}, "value_truncated": false } ], "omitted_keys": [] }`.
A key whose value doesn't fit in `max_total_bytes` is left out and named in `omitted_keys`; smaller
ones after it are still returned. Read it with `key`.

#### `defaults_set`

| Argument | Type | |
|---|---|---|
| `key` | string, required | |
| `value` | typed value, required | `{"type": "bool", "value": true}` |
| `suite` | string | |

Returns the key and value once the app reports it stored, as `defaults_get` returns one key:
`{ "suite": null, "key": …, "value": {…}, "value_truncated": false }`.
The app's report confirms the write when it holds the same value at the wire's resolution: dates
travel in milliseconds, so dates less than a millisecond apart count as the same, and a value read with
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

`request_id` (required), `max_body_bytes` (0–262 144, default 16 384, per body). The summary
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
A body the command can't hold (binary, or recorded only in part) is read from the file `request-body`
instead, and `note` says why.
Every argument is single-quoted for a POSIX shell.

### Mocks

A rule answers matching requests inside the app instead of the network. Rules belong to an app
(`app_id`), apply to every launch while Lantern is connected, and are tried in order: the first
enabled match wins.

A rule as `mocks_list` returns it:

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
| `method` | string or `null` | `null`, omitted or blank: any method. |
| `status` | integer 100–599 | Default 200. |
| `headers` | `[{name, value}]` | A JSON body without `Content-Type` gets `application/json`. |
| `body` / `body_base64` | string | One of the two. |
| `delay_seconds` | number 0–60 | |
| `enabled` | boolean | Default true. |
| `name` | string | Label in Lantern's list. |

Every mock tool also takes `app_id`; without it, the app of `session_id` (or of the only connected
app) is used. Results carry `app_id`.

The tools that change rules return them without headers and body (the caller just sent those,
and a body can be large), with the body's length instead:

```json
{ "rule_id": "…", "enabled": true, "name": "Menu down", "method": "GET",
  "url_pattern": "https://api.example.com/menu*", "status": 503, "body_bytes": 16, "delay_seconds": 1.5 }
```

#### `mocks_list`

| Argument | Type | |
|---|---|---|
| `limit` | integer 1–500 | Rules from the top of the list. Default 50. |
| `max_body_bytes` | integer 0–65 536 | Longest body returned, per rule. Default 4096. |

`{ "app_id": "coffee.brew.ios", "total_rules": 3, "returned": 3, "rules": [ … ] }`.

#### `mocks_add`

Adds at the end of the list and sends the list to the app's connected sessions.
`{ "app_id": …, "rule": { …without headers and body… }, "applied_to_sessions": [ids], "note": null }`.
`applied_to_sessions` are the connected sessions that have the rule now; when there are none, `note`
says why (the app isn't running, or its SDK is too old for mocks). Validated as Lantern's editor validates; a failure is a tool error
saying why. The app receives an app's whole list in one message of at most 1 MB, bodies (as
base64) included: a change that would take the list over it is refused, and nothing is changed.

#### `mocks_update`

`rule_id` (required) and any rule fields; the others stay, as do those given as `null` (except
`method`, where `null` means any). The rule keeps its place. Answers like `mocks_add`.

#### `mocks_remove`

`rule_ids` (required, array). `{ "app_id": …, "removed": [ids], "not_found": [ids] }`.

#### `mocks_set_enabled`

`enabled` (required), and `rule_ids` or `all_rules: true`.
`{ "app_id": …, "rules": [ { "rule_id": "…", "enabled": false, "name": "Menu down" } ],
"applied_to_sessions": [ids], "note": null }`, the last two as in `mocks_add`.
All or nothing: if one of the rules fails validation (one saved by an older Lantern, say), the
error names it and no rule is changed.

### Logs

#### `logs_query`

| Argument | Type | |
|---|---|---|
| `min_level` | `debug` \| `info` \| `notice` \| `warning` \| `error` \| `fault` | This level and above. |
| `category` | string | Exact category. |
| `origin` | `lantern` \| `system` \| `stdout` | `lantern`: the SDK's log call. `system`: os_log / NSLog / logcat. `stdout`: print, stdout and stderr. |
| `text` | string | Message or category contains this. |
| `since` | ISO 8601 | |
| `limit` | integer 1–1000 | Default 100. |
| `max_message_chars` | integer 1–100 000 | Longest message returned. Default 500. |

```json
{ "total_matches": 3, "returned": 3, "entries": [ {
    "id": "…", "time": "…", "level": "error", "origin": "lantern", "subsystem": "coffee.brew.ios",
    "category": "Checkout", "message": "Payment declined", "location": "CheckoutView.swift:42" } ] }
```

#### `logs_clear`

`{ "cleared": true }`.

### Files

Paths are relative to the app's sandbox root; `""` is the root. Shared containers (App Groups)
appear at the root as `@group.id` folders. The app refuses paths that resolve outside these.
A leading `/` or `./`, doubled slashes and `.` segments are dropped: `/Documents//./a.txt` is
`Documents/a.txt`.

#### `files_list`

`path` (default `""`), `offset` (items to skip, default 0). At most 1000 items, folders first;
when `truncated`, `offset` + 1000 gets the next ones.

```json
{ "path": "Documents", "total_items": 3, "offset": 0, "truncated": false, "items": [ {
    "name": "notes.txt", "path": "Documents/notes.txt", "is_directory": false, "is_symbolic_link": false,
    "size": 55, "child_count": null, "modified": "…" } ] }
```

`size` is `null` for folders; `child_count` is `null` for files.

#### `files_read`

`path` (required), `offset` (byte to start at, default 0), `max_bytes` (1–524 288, default 65 536),
`encoding` (`auto` or `base64`). A bytes object plus `path` and `offset`; `size` is the whole file's.
When `truncated`, read on from `offset` + `returned_bytes`. An SDK older than 0.5 answers a read
through a symbolic link under its target's name, which isn't taken for the answer: read the target.

#### `files_delete`

`path` (required; not the root). Deletes a file or a whole folder; a symbolic link is removed, not
its target. `{ "deleted": "Documents/notes.txt" }`.

Waits up to a minute for the app to confirm (a large folder takes a while). When it doesn't, the
error says the outcome is unknown: the delete may still finish. Check with `files_list` before
deleting again.

### Databases

The app's SQLite databases (Core Data, SwiftData, GRDB, plain SQLite), **read-only**. Paths are the
files tools' paths. For a Simulator app the host reads the files from the app's container itself,
so these tools also work for a disconnected session while its container exists; elsewhere they
need the app connected, with an SDK that has the database plugin (0.6 or later).

#### `database_list`

No arguments. The files in the sandbox and App Group containers that start with SQLite's header,
whatever their name, sorted by path. The search looks at 20,000 files at most and goes ten folders deep.

```json
{ "databases": [ { "path": "Library/Application Support/default.store", "size": 421888,
    "wal_size": 32992, "modified": "…" } ] }
```

`wal_size` is `null` when there is no write-ahead log next to the file.

#### `database_schema`

`path` (required).

```json
{ "path": "Library/Application Support/default.store", "tables": [ {
    "name": "ZORDER", "kind": "table", "internal": false, "row_count": 48, "sql": "CREATE TABLE ZORDER (…)",
    "columns": [ { "name": "Z_PK", "type": "INTEGER", "primary_key": true, "nullable": true } ] } ] }
```

`kind` is `table` or `view`. `internal` marks the store's own bookkeeping (`sqlite_*`, and Core
Data's `Z_*` tables such as `Z_PRIMARYKEY`); Core Data and SwiftData name an entity's table `Z` +
its name (`ZORDER`) and its attributes the same way (`ZDRINKNAME`). `row_count` is `null` for views
and for tables not counted in time (1 second for all of them, 0.1 without a write-ahead log).

#### `database_query`

`path` and `sql` (required), `max_rows` (1–1000, default 100). Exactly one statement, and only one
that reads: `SELECT`, `WITH …`, read-only `PRAGMA`s, `EXPLAIN`. Anything that could change data is
refused with an error; a statement is stopped after 5 seconds.

```json
{ "path": "…", "columns": ["ZDRINKNAME", "ZPRICE", "ZPHOTO"], "returned": 1, "has_more_rows": true,
  "duration_ms": 3, "rows": [ [ "Flat White", 4.8,
    { "encoding": "base64", "content": "/9g=", "size": 2, "returned_bytes": 2, "truncated": false } ] ] }
```

Values are JSON where JSON has the type: `null`, integers, numbers, strings. NaN and infinities are
the strings `"NaN"`, `"+Infinity"`, `"-Infinity"`. Text over 1000 characters ends in
`… [truncated: N more characters]`; a blob is a bytes object (base64, at most 256 bytes).
`has_more_rows` is `true` when the statement had more rows than `returned`: past `max_rows`, or
past what fits in a result (rows stop at about 800 KB of JSON). `ATTACH` and pragmas given a value
(other than `table_info(name)` and similar) are refused too. A database without a write-ahead log
gets 1 second per statement, since the app can't save while it is read.

### Push

#### `push_status`

Asks the app when it is connected (`is_live: true`), else returns the last state it reported.

```json
{ "authorization": "authorized", "alerts_enabled": true, "badges_enabled": true, "sounds_enabled": true,
  "registered_for_remote_notifications": true, "can_send": true, "is_live": true,
  "delivered_count": 1, "delivered": [ {
    "id": "…", "date": "…", "title": "Your order is ready", "subtitle": "", "body": "…",
    "category": "", "thread_id": "", "is_remote": true, "user_info": { "aps": { … } } } ] }
```

`authorization`: `notDetermined`, `denied`, `authorized`, `provisional`, `ephemeral`, `unknown`.
At most 50 notifications, newest first.

#### `push_send`

`payload` (required): a JSON object or JSON text in APNs format, checked like Lantern's editor
checks it (a JSON object with an `aps` dictionary). Delivered through the platform's real path
(`simctl push` for an iOS Simulator), so banners, `willPresent`, `didReceive` and launching a
terminated app all happen. Virtual devices only for now. `{ "delivered": true, "payload_bytes": 53 }`.

#### `push_clear_delivered`

Empties the app's Notification Center; returns the new status as `push_status` does.

### Virtual devices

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

## Implementing the catalog in another host

Another host that speaks Lantern's protocol implements the same contract:

1. **Same tools.** The names, arguments, result keys and annotations above, unchanged. Tools that
   don't apply on a platform still exist and return a tool error saying why (e.g. `push_send` for a
   physical device).
2. **Same conventions.** Keys always present, ISO 8601 UTC dates, bytes objects, `total_matches` /
   `returned`, schema-checked arguments, tool errors for anything the model can act on.
3. **A local, per-user transport.** A channel only the current user can open (a Unix socket with
   mode `0600`, or its equivalent on the host's system), never a TCP port. Ship a stdio bridge next to the app that relays to it and answers on its own
   when the app is closed, as `lantern-mcp` does.
4. **One model.** Tools call the host's own session model, the one its UI uses, through a narrow
   interface like `LanternInspector` / `InspectedSession`.

The Swift implementation is in `Sources/LanternMCP` (protocol, tools, transport) and
`Apps/Mac/MCP` (the adapter); `Tests/LanternMCPTests` pins the catalog and its behaviour.
