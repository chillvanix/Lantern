# Discovery and transport

[← The Lantern wire protocol](README.md)

The connection is a reliable, ordered byte stream. How a host reaches the app depends on where
the app runs. In every case the app listens only where nothing on a network can reach it, and
needs no network or local-network permission.

## Simulators and Mac apps: loopback ports

The app listens on TCP `127.0.0.1`, on the **first free port of 47210–47229**. iOS Simulators
share the Mac's loopback interface, so up to 20 apps (in any number of Simulators, plus Mac apps
using the SDK) can listen at once.

The host probes every port in the range about every 1.5 seconds with a plain `connect()`, and
opens a real connection only where something listens. A probe that connects and closes is
harmless: the app drops a connection that sends no hello within 3 seconds ([Handshake and versions](handshake.md)).

| TCP option (both sides SHOULD set) | Value | Why |
|---|---|---|
| `TCP_NODELAY` | on | Messages are small and interactive. |
| Keep-alive | idle 5 s, interval 2 s, 3 probes | The host notices a killed app within seconds. |

If the app's listener fails (iOS tears listeners down while an app is suspended), the app binds
again every 2 seconds, again on the first free port.

## iOS devices over USB: usbmuxd

A cabled iPhone's loopback interface is reachable through **usbmuxd**, the daemon Xcode and
Finder use. The host talks to it over `/var/run/usbmuxd`, a Unix socket.

usbmuxd messages have a 16-byte little-endian header followed by an XML property list:

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | total length, header included |
| 4 | 4 | version: `1` (plist) |
| 8 | 4 | message type: `8` (plist) |
| 12 | 4 | tag, echoed in the reply |

Every request dictionary carries `MessageType`, `ClientVersionString` and `ProgName`.

- **`ListDevices`** → `DeviceList`: an array of `{DeviceID, Properties: {SerialNumber,
  ConnectionType}}`. Only devices whose `ConnectionType` is `USB` can reach a loopback port;
  `Network` (Wi-Fi sync) devices can't.
- **`Connect`** with `DeviceID` and `PortNumber` — the port **in network byte order**, i.e.
  `htons(port)` stored as an integer. The reply's `Number` is `0` on success; from then on the
  same socket is a raw byte tunnel to that port on the device, and the Lantern protocol starts
  ([Framing](framing.md), [Handshake and versions](handshake.md)). Any other number means nothing listens there.

The host probes the same 47210–47229 range on each USB device with `Connect` requests.

## Which host speaks to which app

A host may find the same app process twice (for example through two probes racing). The app's
`AppInfo.sessionID` ([app](channels/app.md)) is unique per process; a host keeps the first connection for a
session and closes the other.
