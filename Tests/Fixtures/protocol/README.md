# Lantern protocol fixtures

Golden samples of every Lantern wire message, recorded from the Swift models. They are
the contract for every implementation of the protocol: docs/protocol.md says what the
messages mean; these files say exactly what they look like.

Generated files: don't edit by hand. To re-record after a deliberate change:

    LANTERN_RECORD_FIXTURES=1 swift test --filter ProtocolFixture

then review the diff — every changed line is a change other implementations must make.

## Layout

- `<plugin>.<host|device>.<case>[.<variant>].json` — one message body. `host` messages
  go from the Mac or Windows app to the inspected app, `device` messages the other way.
  `<case>` is the message's single top-level key. Sorted keys and indentation are only
  for reading; on the wire key order and whitespace are free.
- `frames/<name>.bin` — the same message as a complete frame: 4-byte big-endian length,
  1-byte plugin id length, plugin id, then the body as compact JSON with sorted keys.
- `frames/invalid/*.bin` — frames a receiver must reject (and close the connection):
  zero length, over the 64 MiB frame limit, over the 1 MiB limit for host messages,
  a plugin id longer than the payload, a plugin id that isn't UTF-8.

## Passing

An implementation passes when, for every `.json` file:

1. decoding it into its message type succeeds, and encoding the result again gives a
   document *semantically* equal to the file — same keys, same types (`true` is not
   `1`), same values, integers compared exactly (`9007199254740993` must survive);
2. encoding the model built from the same values gives that document too;

and every `frames/*.bin` decodes to its `.json` twin, and re-encoding that envelope
with the same body bytes reproduces the `.bin` file byte for byte.
