# Message encoding

[← The Lantern wire protocol](README.md)

Bodies are JSON as produced by Swift's `JSONEncoder` for the models in
`Sources/LanternKit` (synthesized `Codable`), with the strategies in `WireCoding`. Key order
and whitespace are not significant; `/` MAY be escaped as `\/`.

## Messages: one key per case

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

## Structs and fields

- Structs are objects keyed by field name.
- An optional field that is absent is **omitted**. Decoders MUST also accept an explicit
  `null` for it, and MUST accept its absence even where the sender always sends it — that's
  how older peers stay readable.
- Decoders MUST ignore keys they don't know.
- A required field that is missing makes the message undecodable.

## Scalar types

| Type | JSON | Notes |
|---|---|---|
| `String` | string | Any Unicode, including `\u0000`. |
| `Bool` | `true` / `false` | Never `0`/`1`. |
| `Int`, `Int64` | number, no fraction | 64-bit signed. Decoders MUST NOT read integers through a binary double: `9007199254740993` must survive. |
| `Double` | number | Shortest round-trip form (`0.1`, not `0.1000000015`). Integral values MAY be written as `3` or `3.0`. |
| non-finite `Double` | `"NaN"`, `"+Infinity"`, `"-Infinity"` | These three strings, only where a decimal is expected. |
| `Date` | number | **Milliseconds since 1970-01-01T00:00:00Z.** Senders SHOULD write whole milliseconds; decoders MUST accept a fraction. |
| `TimeInterval` (durations, delays) | number | Seconds, fraction allowed. |
| `Data` | string | Standard base64 (RFC 4648 [Message encoding](#)) with `=` padding, no line breaks. |
| `UUID` | string | Canonical `8-4-4-4-12` hex. Senders write **uppercase**; decoders MUST accept either case. |
| String enums (`HTTPTransaction.State`, `LogEntry.Origin`, …) | string | The case name, e.g. `"osLog"`. |
| `LogLevel` | number | `0` debug, `1` info, `2` notice, `3` warning, `4` error, `5` fault. |
| `PluginID` | string | Open-ended: unknown values are valid and must be tolerated. |

## Typed values (`PlistValue`)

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
| `date` | ms since 1970, or `"+Infinity"` / `"-Infinity"` / `"NaN"` (an app can store `Date(timeIntervalSinceReferenceDate: .infinity)`) |
| `data` | base64 string |
| `array` | array of typed values |
| `dictionary` | object: key → typed value |

Containers nest: `{"type":"array","value":[{"type":"integer","value":2},{"type":"bool","value":false}]}`.
Senders MUST NOT nest them deeper than 64 levels, and decoders MAY refuse deeper values. The SDK
replaces what lies deeper with the string `(nested too deep to show)`.
See `defaults.host.set.*.json` for one fixture per kind, and `defaults.device.snapshot.ios.json`
for nesting, `±Infinity` (a date too), `NaN`, `Int.max` and `5e-324`.
