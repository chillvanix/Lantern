# Security

[← The Lantern wire protocol](README.md)

Lantern exposes an app's insides, so the SDKs only run in debug builds, and they only accept
connections that can come from the developer's own machine:

- The app listens on `127.0.0.1` only — reachable from the Mac running the Simulator, or
  through usbmuxd over a cable; never from the network.
- Hosts can't escape the files roots ([files](channels/files.md)), and an app limits what it accepts from a host to
  1 MiB per frame.
- Databases are only read: the [database channel](channels/database.md) opens them read-only and
  refuses any statement that could write, so a host can't change an app's data through it.
- The SDKs replace the values of configured headers before recording them (by default
  `Authorization`, `Proxy-Authorization`, `Cookie`, `Set-Cookie` and `X-API-Key`).
