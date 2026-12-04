//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Testing
@testable import LanternHost
@testable import LanternKit

@Suite("Android discovery")
struct AndroidSourceTests {
    private let brew = "lantern_coffee.brew_100"
    private let notes = "lantern_dev.notes_200"

    private func source(_ fake: FakeADB) -> AndroidSource {
        AndroidSource(locateADB: { fake.adb })
    }

    // MARK: Finding apps

    @Test func withoutAdbTheSourceIsQuietlyUnavailable() async {
        let report = await AndroidSource(locateADB: { nil }).scan(skipping: [])
        #expect(report == .unavailable(AndroidSource.adbMissing))
        #expect(report.listening.isEmpty)
    }

    @Test func reportsEveryAppOnEveryOnlineDevice() async {
        let fake = FakeADB()
        fake.attach("emulator-5554", .init(model: "sdk_gphone64_arm64", sockets: [brew, notes]))
        fake.attach("R5CT1", .init(model: "Pixel_9", sockets: [brew]))
        fake.attach("emulator-5556", .init(state: "offline", sockets: [notes]))

        let report = await source(fake).scan(skipping: [])
        #expect(report.listening == [
            .adb(serial: "emulator-5554", socketName: brew),
            .adb(serial: "emulator-5554", socketName: notes),
            .adb(serial: "R5CT1", socketName: brew),
        ])
        #expect(report.devices == ["sdk gphone64 arm64", "Pixel 9"])
        #expect(report.availability == .available)
        #expect(report.notice == nil)
    }

    @Test func aDeviceWaitingForPermissionIsANotice() async {
        let fake = FakeADB()
        fake.attach("R5CT1", .init(state: "unauthorized"))
        let report = await source(fake).scan(skipping: [])
        #expect(report.devices.isEmpty)
        #expect(report.notice == "Allow USB debugging on R5CT1 to see its apps.")
    }

    @Test func aFailingShellKeepsTheAppsAlreadyConnected() async throws {
        let fake = FakeADB()
        fake.attach("emulator-5554", .init(sockets: [brew]))
        let source = source(fake)
        _ = await source.scan(skipping: [])
        _ = try await source.connection(to: .adb(serial: "emulator-5554", socketName: brew))

        fake.update("emulator-5554") { $0.shellFails = true }
        #expect(await source.scan(skipping: []).listening == [.adb(serial: "emulator-5554", socketName: brew)])
        #expect(fake.forwards.count == 1)
    }

    // MARK: The forward lifecycle

    @Test func aConnectionForwardsAPortAndClosingRemovesIt() async throws {
        let fake = FakeADB()
        fake.attach("emulator-5554", .init(sockets: [brew]))
        let source = source(fake)
        let route = AppRoute.adb(serial: "emulator-5554", socketName: brew)
        _ = await source.scan(skipping: [])

        let connection = try await source.connection(to: route)
        let forward = try #require(fake.forwards.first)
        #expect(forward.remote == "localabstract:\(brew)")
        #expect(connection.endpoint == .hostPort(host: .ipv4(.loopback), port: .init(rawValue: forward.localPort)!))

        await source.connectionDidClose(connection)
        #expect(fake.forwards.isEmpty)
        #expect(fake.forwardChanges == [
            ["-s", "emulator-5554", "forward", "tcp:0", "localabstract:\(brew)"],
            ["-s", "emulator-5554", "forward", "--remove", "tcp:\(forward.localPort)"],
        ])
    }

    @Test func anAppThatQuitLosesItsForwardAtTheNextScan() async throws {
        let fake = FakeADB()
        fake.attach("emulator-5554", .init(sockets: [brew, notes]))
        let source = source(fake)
        _ = await source.scan(skipping: [])
        let brewConnection = try await source.connection(to: .adb(serial: "emulator-5554", socketName: brew))
        _ = try await source.connection(to: .adb(serial: "emulator-5554", socketName: notes))

        fake.update("emulator-5554") { $0.sockets = [notes] }
        #expect(await source.scan(skipping: []).listening == [.adb(serial: "emulator-5554", socketName: notes)])
        #expect(fake.forwards.map(\.remote) == ["localabstract:\(notes)"])

        // Its connection notices later; there's nothing left to remove.
        fake.clearCommands()
        await source.connectionDidClose(brewConnection)
        #expect(fake.forwardChanges.isEmpty)
    }

    @Test func anUnpluggedDeviceTakesItsForwardsWithoutCommands() async throws {
        let fake = FakeADB()
        fake.attach("emulator-5554", .init(sockets: [brew]))
        fake.attach("R5CT1", .init(sockets: [brew]))
        let source = source(fake)
        _ = await source.scan(skipping: [])
        let onEmulator = try await source.connection(to: .adb(serial: "emulator-5554", socketName: brew))
        _ = try await source.connection(to: .adb(serial: "R5CT1", socketName: brew))

        fake.detach("emulator-5554") // the emulator shut down
        fake.clearCommands()
        let report = await source.scan(skipping: [])
        #expect(report.listening == [.adb(serial: "R5CT1", socketName: brew)])
        await source.connectionDidClose(onEmulator)
        #expect(fake.forwardChanges.isEmpty)
        #expect(fake.forwards.map(\.serial) == ["R5CT1"])
    }

    @Test func reconnectingToTheSameAppMakesAFreshForward() async throws {
        let fake = FakeADB()
        fake.attach("emulator-5554", .init(sockets: [brew]))
        let source = source(fake)
        let route = AppRoute.adb(serial: "emulator-5554", socketName: brew)
        _ = await source.scan(skipping: [])

        let first = try await source.connection(to: route)
        let second = try await source.connection(to: route)
        // The first one's close comes late; it must not take the second one's forward.
        await source.connectionDidClose(first)
        #expect(fake.forwards.count == 1)
        await source.connectionDidClose(second)
        #expect(fake.forwards.isEmpty)
    }

    @Test func staleForwardsAreRemovedWhenADeviceIsFirstSeen() async {
        let fake = FakeADB()
        fake.attach("emulator-5554", .init(sockets: [brew]))
        fake.attach("R5CT1", .init(sockets: []))
        // Left by an earlier run: one to an app that quit since, one to an app still running,
        // and forwards that aren't Lantern's.
        fake.addForward("emulator-5554", port: 40_001, to: "lantern_coffee.brew_99")
        fake.addForward("emulator-5554", port: 40_002, to: brew)
        fake.addForward("emulator-5554", port: 9_222, to: "chrome_devtools_remote")
        fake.addForward("R5CT1", port: 40_003, to: "lantern_dev.notes_7")
        let source = source(fake)

        _ = await source.scan(skipping: [])
        #expect(fake.forwards.map(\.localPort) == [40_002, 9_222])

        // Only once per device: later scans leave forwards to live apps alone.
        fake.addForward("emulator-5554", port: 40_004, to: "lantern_coffee.brew_98")
        fake.clearCommands()
        _ = await source.scan(skipping: [])
        #expect(!fake.commands.contains(["forward", "--list"]))
        #expect(fake.forwards.count == 3)
    }

    /// Quitting Lantern removes its forwards; adb would otherwise keep them until it restarts.
    @Test func releasingRemovesEveryForwardThisSourceMade() async throws {
        let fake = FakeADB()
        fake.attach("emulator-5554", .init(sockets: [brew, notes]))
        fake.addForward("emulator-5554", port: 9_222, to: "chrome_devtools_remote")
        let source = source(fake)
        _ = await source.scan(skipping: [])
        _ = try await source.connection(to: .adb(serial: "emulator-5554", socketName: brew))
        _ = try await source.connection(to: .adb(serial: "emulator-5554", socketName: notes))

        await source.releaseAll()
        #expect(fake.forwards.map(\.localPort) == [9_222])
    }

    /// Quitting while adb is still making a forward: the cleanup has already run when adb
    /// answers, so the connection removes its own forward instead of leaking it.
    @Test func aForwardMadeWhileReleasingIsRemovedAtOnce() async throws {
        let fake = FakeADB()
        fake.attach("emulator-5554", .init(sockets: [brew]))
        let runner = HeldForwards(fake)
        let source = AndroidSource(locateADB: { runner.adb })
        _ = await source.scan(skipping: [])

        let opening = Task { try await source.connection(to: .adb(serial: "emulator-5554", socketName: brew)) }
        await runner.untilHeld()
        await source.releaseAll()
        runner.letThrough()

        await #expect(throws: DiscoveryError.released) { try await opening.value }
        #expect(fake.forwards.isEmpty)
        #expect(fake.forwardChanges.count == 2) // made, then removed
    }

    @Test func aReleasedSourceOpensNoMoreConnections() async {
        let fake = FakeADB()
        fake.attach("emulator-5554", .init(sockets: [brew]))
        let source = source(fake)
        await source.releaseAll()
        await #expect(throws: DiscoveryError.released) {
            try await source.connection(to: .adb(serial: "emulator-5554", socketName: brew))
        }
        #expect(fake.forwards.isEmpty)
    }

    @Test func connectingToAnotherSourcesRouteIsRefused() async {
        let source = source(FakeADB())
        await #expect(throws: DiscoveryError.foreignRoute(.loopback(port: 47_210))) {
            try await source.connection(to: .loopback(port: 47_210))
        }
    }
}
