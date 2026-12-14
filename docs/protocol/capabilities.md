# Capabilities

[← The Lantern wire protocol](README.md)

`AppInfo.capabilities` lists behaviour beyond the plugins themselves, so hosts can check before
offering it. Unknown capabilities are ignored.

| Capability | Meaning | Since |
|---|---|---|
| `network.mocks` | Applies `network.setMocks`. | SDK 0.4 |
