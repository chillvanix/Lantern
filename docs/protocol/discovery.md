# Discovery and transport

[← The Lantern wire protocol](README.md)

The connection is a reliable, ordered byte stream. How a host reaches the app depends on where
the app runs. In every case the app listens only where nothing on a network can reach it, and
needs no network or local-network permission.

## Simulators and Mac apps: loopback ports

The app listens on TCP `127.0.0.1`, on the **first free port of 47210–47229**. iOS Simulators
share the Mac's loopback interface, so up to 20 apps (in any number of Simulators, plus Mac apps
using the SDK) can listen at once.

The host probes every port in the range about every 0.1 seconds with a plain `connect()`, and
opens a real connection only where something listens. A probe that connects and closes is
harmless: the app drops a connection that sends no hello within 3 seconds ([Handshake and versions](handshake.md)).
The interval is short because an app's mock rules reach it only once a host has connected: the
sooner a host finds it, the more of its launch requests can be mocked. The app, for its part,
starts listening as soon as `start()` returns.

| TCP option (both sides SHOULD set) | Value | Why |
|---|---|---|
| `TCP_NODELAY` | on | Messages are small and interactive. |
| Keep-alive | idle 5 s, interval 2 s, 3 probes | The host notices a killed app within seconds. |

If the app's listener fails (iOS tears listeners down while an app is suspended), the app binds
again every 2 seconds, again on the first free port.

### The doorbell

Probing alone leaves up to one interval between an app starting to listen and the host finding
it. So the host also listens on TCP `127.0.0.1:47209`, and an app in a Simulator (or a Mac app)
connects there once, right after its listener is up, and closes at once: no data either way.
On that ring the host probes the loopback range immediately. A ring carries nothing to trust;
it only makes the host look sooner. If the port is taken (a second host on the Mac), that host
finds apps by probing alone. On a device nothing listens on the phone's `47209`, so the ring
fails at once and probing over usbmuxd finds the app.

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

The host probes the same 47210–47229 range on each USB device with `Connect` requests. Each one
is a round trip through usbmuxd, so the Mac app probes the whole range (and lists devices) about
every 1.5 seconds, and in between only the two lowest ports nothing holds: a newly launched app
takes the first free port. Those two are probed every 0.1 seconds, and every 0.02 seconds for
30 seconds after an app on that device disconnected, when a relaunch (Xcode's Run) is likely. A
probe costs usbmuxd about 0.7 ms, so the fast pace isn't kept up all the time.

## Which host speaks to which app

A host may find the same app process twice (for example through two probes racing). The app's
`AppInfo.sessionID` ([app](channels/app.md)) is unique per process; a host keeps the first connection for a
session and closes the other.
