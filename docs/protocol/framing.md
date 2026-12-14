# Framing

[← The Lantern wire protocol](README.md)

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
- The body is one JSON document ([Message encoding](encoding.md)), UTF-8, without a byte-order mark. Frames are not
  compressed, and the body is not terminated: its length follows from `length`.

A receiver MUST treat each of these as a protocol violation and **close the connection**:

| Condition | Fixture |
|---|---|
| `length` is 0 | `frames/invalid/zero-length.bin` |
| `length` is over the receiver's limit ([Limits](limits.md)): 64 MiB, or 1 MiB for an app reading a host's frames | `over-frame-limit.bin`, `over-host-message-limit.bin` |
| the id length points past the end of the payload | `id-overruns-payload.bin` |
| the plugin id is not valid UTF-8 | `id-not-utf8.bin` |

A sender MUST NOT send a frame the receiver is guaranteed to reject; it reports the problem
locally instead (the Mac app, for example, refuses to send mock rules over 1 MiB).

A frame with a **plugin id the receiver doesn't know** is valid; the receiver ignores it. A
body that doesn't decode as a message of the plugin's channel is dropped and logged, and the
connection stays open — except for the handshake ([Handshake and versions](handshake.md)).

Writes from one sender are ordered: frames arrive in the order they were sent.
