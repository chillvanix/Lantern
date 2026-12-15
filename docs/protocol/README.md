# The Lantern wire protocol

**Version 2** · the contract between an inspected app and the host that inspects it

Lantern has two sides. The **app** (the *device* side) runs an SDK — the Swift package or the
SDK-free Simulator library — and answers questions about itself. The **host** — the Mac app —
finds apps, connects to them and shows what they say. These documents specify everything that
travels between the two, precisely enough to write either side in any language without reading
the Swift sources.

The normative companion to these documents is the set of **golden fixtures** in
[`Tests/Fixtures/protocol`](../../Tests/Fixtures/protocol): one JSON file per message variant,
framed binary samples, and frames that must be rejected. Where these documents and a fixture
disagree, the fixture is right and the documents have a bug. See [Conformance](conformance.md).

The key words MUST, SHOULD and MAY are used as in RFC 2119.

## Contents

| Topic | What it covers |
|---|---|
| [Overview](#overview) | The two sides and the shape of a session |
| [Discovery and transport](discovery.md) | Loopback ports, usbmuxd, duplicate connections |
| [Framing](framing.md) | The length-prefixed frame and what a receiver must reject |
| [Message encoding](encoding.md) | JSON rules, scalar types, typed values (`PlistValue`) |
| [Handshake and versions](handshake.md) | Hello, incompatibility, when the version changes |
| [Channels](#channels) | One file per plugin: [app](channels/app.md) · [defaults](channels/defaults.md) · [network](channels/network.md) · [logs](channels/logs.md) · [files](channels/files.md) · [database](channels/database.md) · [push](channels/push.md) |
| [Capabilities](capabilities.md) | Behaviour an app announces beyond its plugins |
| [Limits](limits.md) | Every size, rate and timeout |
| [Security](security.md) | Who can connect, and what an app accepts |
| [Conformance](conformance.md) | Testing an implementation against the fixtures; re-recording |
| [History](#history) | What each protocol version changed |

## Overview

```
  host (Mac app)                                     app (SDK inside it)
  ──────────────                                     ───────────────────
  finds the app ────────── TCP / tunnel ───────────▶ listens on loopback
  hello(hostName, protocolVersion)  ───────────────▶
                                    ◀─────────────── hello(AppInfo)
                                    ◀─────────────── initial state of every plugin
  commands (fetch, set, list, …)    ───────────────▶
                                    ◀─────────────── replies and live updates
```

- One connection carries one host's session with one app process. An app accepts any number
  of hosts at once; each gets the same live updates.
- All traffic is **frames** ([Framing](framing.md)). A frame names a **plugin** — `app`, `defaults`, `network`,
  `logs`, `files`, `database`, `push` — and carries one JSON message of that plugin's **channel** ([Channels](#channels)).
- Each channel has two message types: **host messages** (host → app) and **device messages**
  (app → host).
- The app never starts a conversation: it says nothing until a host has introduced itself.

## Channels

Each channel's page lists the host messages, the device messages with their JSON shape, and what the
app sends when a host connects. The fixture for a message is
`<plugin>.<host|device>.<case>[.<variant>].json`.

| Channel | Plugin id | Carries |
|---|---|---|
| [app](channels/app.md) | `app` | The handshake and `AppInfo` |
| [defaults](channels/defaults.md) | `defaults` | User defaults, read and written |
| [network](channels/network.md) | `network` | Recorded HTTP traffic and mock rules |
| [logs](channels/logs.md) | `logs` | Log entries from every source the SDK captures |
| [files](channels/files.md) | `files` | The sandbox's files: listing, reading, deleting |
| [database](channels/database.md) | `database` | SQLite databases: finding them, their tables, read-only queries |
| [push](channels/push.md) | `push` | Notification permission and delivered notifications |

## History

| Version | SDK | Changes |
|---|---|---|
| 2 | 0.2 – 0.6 | The first published version. Later releases only added optional fields (`HTTPTransaction.redirectedTo`, `AppInfo.isInjected`, …), `network.setMocks` behind the `network.mocks` capability, and the `database` plugin (0.6), all of which older peers ignore. |
