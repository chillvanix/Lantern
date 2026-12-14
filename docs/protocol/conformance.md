# Conformance

[← The Lantern wire protocol](README.md)

The fixtures in [`Tests/Fixtures/protocol`](../../Tests/Fixtures/protocol) are recorded from the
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
