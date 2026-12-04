//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import Network

/// Android apps on devices and emulators, found and reached with adb (docs/protocol.md §2.3):
///
/// 1. `adb devices -l` lists the devices.
/// 2. `adb shell cat /proc/net/unix` on each lists the Lantern apps listening there.
/// 3. `adb forward tcp:0 localabstract:<socket>` gives each app a local TCP port, which is
///    then an ordinary Lantern connection.
///
/// The source owns the forwards it makes. Each lives exactly as long as its connection: it
/// is removed when the connection closes and when the app's socket disappears, and adb drops
/// a device's forwards by itself when the device goes away. A forward left behind by an
/// earlier run (Lantern quit, or crashed, with an app connected) is removed when its app is
/// gone, the first time the device is seen.
///
/// An actor: scans, connections and their callbacks come from different tasks, and every
/// `await adb` lets another call run in between. Two rules keep the records true anyway:
/// a forward leaves ``forwards`` *before* the command that removes it, so no other call
/// removes it twice; and a forward is only recorded once adb made it, after which
/// ``connection(to:)`` checks whether the source was released in the meantime and, if
/// so, removes that forward itself instead of leaving it behind.
public actor AndroidSource: DiscoverySource {
    public nonisolated let kind = DiscoverySourceKind.android

    /// Shown when adb can't be found: Android support is optional, so this is advice, not an error.
    public static let adbMissing = "Android apps appear once adb is installed: add Android SDK Platform-Tools "
        + "(Android Studio or `brew install android-platform-tools`), or choose adb in Settings."

    private struct Forward {
        let route: AppRoute
        let serial: String
        let port: UInt16
    }

    /// Finds adb anew on every scan, so installing it, or choosing it in Settings, takes
    /// effect without a restart.
    private let locateADB: @Sendable () -> ADB?
    /// The forwards this host made, by the connection that uses each.
    private var forwards: [UUID: Forward] = [:]
    /// Devices online at the previous scan; one that newly appears is checked for stale forwards.
    private var knownSerials: Set<String> = []
    /// Set by ``releaseAll()``: the host is quitting, so no new forward may outlive this call.
    private var isReleased = false

    public init(locateADB: @escaping @Sendable () -> ADB?) {
        self.locateADB = locateADB
    }

    /// Looks for adb with `locator` and runs it with `runner`.
    public init(locator: @escaping @Sendable () -> ADBLocator, runner: any CommandRunner = ProcessCommandRunner()) {
        self.init(locateADB: { locator().locate().map { ADB(executable: $0, runner: runner) } })
    }

    // MARK: - DiscoverySource

    /// Reports every Lantern socket on every online device; `linked` doesn't matter, since
    /// one command per device lists them all.
    public func scan(skipping linked: Set<AppRoute>) async -> DiscoveryReport {
        guard let adb = locateADB() else {
            // Without adb nothing can be removed; adb drops forwards itself when its server stops.
            forwards = [:]
            knownSerials = []
            return .unavailable(Self.adbMissing)
        }
        let devices: [ADBDevice]
        do {
            devices = try await adb.devices()
        } catch {
            return .unavailable("adb isn't working: \(error)")
        }

        let online = devices.filter { $0.state == .online }
        let onlineSerials = Set(online.map(\.serial))
        // A device that went away took its forwards with it.
        forwards = forwards.filter { onlineSerials.contains($0.value.serial) }

        var listening: Set<AppRoute> = []
        for device in online {
            listening.formUnion(await scan(device, with: adb))
        }
        knownSerials = onlineSerials
        return DiscoveryReport(listening: listening, devices: online.map(\.displayName), notice: Self.notice(for: devices))
    }

    public func connection(to route: AppRoute) async throws -> WireConnection {
        guard case .adb(let serial, let socketName) = route else { throw DiscoveryError.foreignRoute(route) }
        guard !isReleased else { throw DiscoveryError.released }
        guard let adb = locateADB() else { throw DiscoveryError.routeGone(route) }
        let port = try await adb.forward(to: socketName, on: serial)
        let forward = Forward(route: route, serial: serial, port: port)
        // The host may have started quitting while adb worked: its cleanup already ran and
        // doesn't know about this forward, so it is undone here.
        guard !isReleased, let nwPort = NWEndpoint.Port(rawValue: port) else {
            await remove([forward])
            throw isReleased ? DiscoveryError.released : DiscoveryError.routeGone(route)
        }
        let connection = WireConnection(to: .hostPort(host: .ipv4(.loopback), port: nwPort))
        forwards[connection.id] = forward
        return connection
    }

    public func connectionDidClose(_ connection: WireConnection) async {
        guard let forward = forwards.removeValue(forKey: connection.id) else { return }
        await remove([forward])
    }

    public func releaseAll() async {
        isReleased = true
        let all = Array(forwards.values)
        forwards = [:]
        await remove(all)
    }

    // MARK: - Steps

    /// The routes of the apps listening on one device, after tidying its forwards.
    private func scan(_ device: ADBDevice, with adb: ADB) async -> Set<AppRoute> {
        let serial = device.serial
        guard let sockets = try? await adb.lanternSockets(on: serial) else {
            // A shell that fails once (the device is busy) must not drop the apps it runs.
            return Set(forwards.values.filter { $0.serial == serial }.map(\.route))
        }
        let routes = Set(sockets.map { AppRoute.adb(serial: serial, socketName: $0.name) })

        // An app that quit: its connection may not have noticed yet, its forward goes now.
        let orphaned = forwards.filter { $0.value.serial == serial && !routes.contains($0.value.route) }
        orphaned.keys.forEach { forwards[$0] = nil }
        await remove(Array(orphaned.values))

        if !knownSerials.contains(serial) {
            await removeStaleForwards(on: serial, keeping: Set(sockets.map(\.name)), with: adb)
        }
        return routes
    }

    /// Removes forwards to Lantern sockets that no longer listen, whoever made them: they
    /// can only ever lead to a closed connection. Forwards to live apps are left alone, as
    /// another host on this Mac may be using them.
    private func removeStaleForwards(on serial: String, keeping live: Set<String>, with adb: ADB) async {
        guard let all = try? await adb.forwards() else { return }
        for forward in all where forward.serial == serial {
            guard let socket = forward.lanternSocketName, !live.contains(socket) else { continue }
            try? await adb.removeForward(localPort: forward.localPort, on: serial)
        }
    }

    private func remove(_ forwards: [Forward]) async {
        guard !forwards.isEmpty, let adb = locateADB() else { return }
        for forward in forwards {
            // Fails harmlessly when adb already dropped it (the device went away).
            try? await adb.removeForward(localPort: forward.port, on: forward.serial)
        }
    }

    private static func notice(for devices: [ADBDevice]) -> String? {
        let waiting = devices.filter { $0.state == .unauthorized }.map(\.displayName)
        guard !waiting.isEmpty else { return nil }
        return "Allow USB debugging on \(waiting.joined(separator: ", ")) to see its apps."
    }
}
