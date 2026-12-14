# The logs channel

[← The Lantern wire protocol](../README.md)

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
a number ([Scalar types](../encoding.md#scalar-types)), `location` is `File.swift:42` for SDK log calls. `origin` says where the SDK
picked the line up:

| `origin` | Source |
|---|---|
| `lantern` | The SDK's own `Lantern.log(…)`. |
| `osLog` | Apple's unified log: `os.Logger`, `OSLog`, `NSLog`. |
| `standardOutput` | stdout/stderr: `print()`, swift-log's default handler. |

Each line is delivered once, by the first of these that captures it.
