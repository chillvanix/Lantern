---
paths:
  - "Sources/LanternKit/**"
  - "Tests/LanternKitTests/**"
  - "Tests/Fixtures/protocol/**"
---

# LanternKit: the wire protocol

Both sides compile this code: the SDK inside the inspected app and the Mac app. Anything here
changes what travels between them, so a change is a protocol change until shown otherwise.

- The protocol is specified in `docs/protocol/` (a file per topic, one per channel), and the
  golden fixtures in `Tests/Fixtures/protocol` are its normative companion. Keep the spec, the
  samples in `Tests/LanternKitTests/Protocol` and the models in step.
- Messages are enums per plugin (`Channel.HostMessage` / `DeviceMessage`) encoded with
  synthesized `Codable`. Renaming a case, an associated-value label or a field renames it on the
  wire.
- Prefer optional fields to required ones, so older peers keep reading newer messages, and
  expect fields to be absent in messages from older apps. A change an older peer can't decode
  bumps `LanternService.protocolVersion`; an optional field or a new plugin doesn't.
- `app.hello` and `app.incompatible` are how two versions find out they disagree, so their
  existing fields stay as they are.
- A new message case needs a sample in `ProtocolSamples*.swift` and its name in
  `ProtocolFixtureTests.expectedCases`, then a re-recorded fixture.
- `SQLiteReader` and `SandboxRoots` live here because both sides read databases with them (the
  SDK in the app, the Mac on a Simulator container), not because they're wire format. Keep them
  read-only and harmless to an app holding the same database: `SQLiteReaderTests` covers writes
  refused, the WAL cases and the limits.
- `WireConnection` runs on its `NWConnection`'s queue as a custom executor; keep callbacks
  synchronous (`assumeIsolated`) so frame order is preserved by construction.
