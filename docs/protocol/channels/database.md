# The database channel

[← The Lantern wire protocol](../README.md)

The app's SQLite databases (Core Data, SwiftData, GRDB and plain SQLite files), **read-only**.

A host that can reach the app's files itself doesn't need this channel: the Mac app reads a
Simulator app's databases straight from its container on the Mac's disk, with the same reader
(`SQLiteReader`) and therefore the same answers. The channel is for apps the host can't reach
on disk, such as on a device.

Paths are the [files channel](files.md)'s: relative to the sandbox root, App Group containers as
`@group.<id>/…`, and they must resolve inside their root (otherwise `failure`).

| Direction | Message | JSON |
|---|---|---|
| host | `list` | `{"list":{}}` |
| host | `schema(path)` | `{"schema":{"path":"Library/Application Support/default.store"}}` |
| host | `query(DatabaseQuery)` | `{"query":{"_0":{"id":"D000…","path":"…","sql":"SELECT …","maxRows":200}}}` |
| host | `watch(path?)` | `{"watch":{"path":"@group.coffee.brew/Orders.sqlite"}}`, `{"watch":{}}` to stop |
| device | `databases([DatabaseFile])` | `{"databases":{"_0":[{"path":"…","size":4096,"modified":…,"walSize":32992}]}}` |
| device | `schema(DatabaseSchema)` | `{"schema":{"_0":{"path":"…","tables":[…]}}}` |
| device | `result(QueryResult)` | `{"result":{"_0":{"id":"D000…","path":"…","columns":[…],"rows":[[…]],"hasMoreRows":true,"duration":0.0125}}}` |
| device | `changed(path)` | `{"changed":{"path":"Library/Application Support/default.store"}}` |
| device | `failure(path, requestID?, message)` | `{"failure":{"path":"…","requestID":"D000…","message":"…"}}` |

- **On connect:** nothing. Finding databases walks the containers, so the app waits until a host asks.
- **`list`** → `databases`: every regular file whose first 16 bytes are SQLite's header
  (`SQLite format 3\0`), whatever its name, sorted by path. `-wal`, `-shm` and `-journal` files are
  a database's parts, not databases. The search goes at most 10 folders deep and stops after
  examining 20,000 files. `walSize` is present when a `-wal` file exists.
- **`schema`** → `schema`: tables and views by name (case-insensitive), each with its columns
  (`PRAGMA table_info`) and, for tables, `rowCount`. Counting shares one 5 s budget; a table it
  doesn't reach has no `rowCount`. A failure carries the path and no `requestID`.
- **`query`** → `result` with the same `id`, or `failure` with `requestID` set to it. Exactly one
  statement (trailing whitespace and comments are fine), and only one SQLite reports as
  read-only (`sqlite3_stmt_readonly`): `SELECT`, read-only `PRAGMA`s, `EXPLAIN`. Anything that
  could write is refused before it runs.
- **`watch`** makes the app report writes to one database, so a host can show it live. While a
  host watches, the app compares the main file's and the `-wal` file's size and modification
  date every **500 ms** and sends `changed` to that host when they moved (once per change seen,
  however many writes it covers). Watching another path replaces the watch; `watch` without a
  path, or disconnecting, ends it. Sending `watch` again for the path already watched keeps the
  app's last comparison, so a change between two of the host's waits is still reported. A path
  outside the roots is answered with `failure` (no `requestID`); a watch that works has no reply.
- Every reply goes to the requesting host only.

**`DatabaseFile`** `{path, size, modified?, walSize?}`: sizes in bytes (64-bit).

**`DatabaseTable`** `{name, kind, columns, rowCount?, sql?}`: `kind` is `"table"` or `"view"`; `sql`
is the stored `CREATE` statement. **`DatabaseColumn`** `{name, type, isPrimaryKey, isNullable}`:
`type` is the declared type, `""` when none was declared.

**`DatabaseQuery`** `{id, path, sql, maxRows}`: `maxRows` is clamped to 1…1,000.

**`QueryResult`** `{id, path, columns, rows, hasMoreRows, duration}`: `rows` holds one array of
`SQLValue` per row, in column order. `hasMoreRows` is `true` when the statement had more rows than
the result carries (`maxRows`, or about 8 MiB of values). `duration` is in seconds.

## Values (`SQLValue`)

A value is an object like a [`PlistValue`](../encoding.md#typed-values-plistvalue), one per SQLite
storage class:

| `type` | `value` |
|---|---|
| `null` | absent |
| `integer` | integer (64-bit) |
| `real` | decimal, or `"NaN"` / `"+Infinity"` / `"-Infinity"` |
| `text` | string |
| `blob` | base64 string |

Text over 64 KiB (in UTF-8) is cut at a character boundary, and a blob over 64 KiB is cut; the
value then carries `totalSize`, the full size in bytes: `{"type":"blob","value":"…","totalSize":5000000}`.

## How the app reads

So that reading never gets in the app's way, every request opens its own connection and closes
it before answering:

- read-only (`SQLITE_OPEN_READONLY`, then `PRAGMA query_only = 1`);
- it waits at most 250 ms for the app's lock, and a statement is interrupted after **5 s**;
- a database in WAL mode with no `-wal` file (no one has it open) is read as immutable, since
  every committed change is then in the main file;
- an encrypted file (SQLCipher) fails to open and is answered with `failure`.
