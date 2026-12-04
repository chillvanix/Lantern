//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
@testable import Lantern
import LanternHost
import LanternKit
import Testing

/// The workspace between its discovery sources and its sessions, with fake sources and an
/// app on a real loopback connection.
@MainActor
@Suite("Workspace", .serialized)
struct WorkspaceTests {

    @Test func anAppASourceReportsBecomesASessionWithItsData() async throws {
        let app = try await FakeApp(.answers)
        defer { Task { await app.stop() } }
        let source = FakeSource()
        await source.setListening([app.route], devices: ["iPhone 17"])
        let workspace = Workspace(mocks: MockStore(fileURL: nil), sources: [source])

        await workspace.scan()
        #expect(workspace.discovery[.loopback] == DiscoveryReport(listening: [app.route], devices: ["iPhone 17"]))
        let connected = await eventually { workspace.sessions.first?.defaults.hasLoaded == true }
        try #require(connected, "No session with the app's defaults")

        let session = try #require(workspace.sessions.first)
        #expect(session.info?.bundleID == app.info.bundleID)
        #expect(session.route == app.route)
        #expect(session.defaults.entries == FakeApp.defaults)
        #expect(workspace.selection == session.id)
        // A route with a live link isn't connected to twice.
        await workspace.scan()
        await settle()
        #expect(await source.connectionRequests == 1)
    }

    @Test func everySourceIsAskedAndEachReportIsKeptByKind() async {
        let simulator = FakeSource(kind: .loopback)
        let android = FakeSource(kind: .android)
        await android.setListening([], devices: ["Pixel 9", "sdk gphone64 arm64"])
        let workspace = Workspace(mocks: MockStore(fileURL: nil), sources: [simulator, android])

        await workspace.scan()
        #expect(workspace.discovery[.loopback] == DiscoveryReport())
        #expect(workspace.discovery[.android]?.devices == ["Pixel 9", "sdk gphone64 arm64"])
    }

    /// An Android app frozen in the background keeps listening without answering; the
    /// workspace must not open a forward to it at every scan.
    @Test func anAppThatNeverSaysHelloIsNotRetriedAtOnce() async throws {
        let app = try await FakeApp(.silent)
        defer { Task { await app.stop() } }
        let source = FakeSource()
        await source.setListening([app.route])
        let workspace = Workspace(mocks: MockStore(fileURL: nil), sources: [source])

        await workspace.scan()
        let silent = await eventually { workspace.unresponsiveRoutes.routes == [app.route] }
        try #require(silent)
        #expect(workspace.sessions.isEmpty)

        await workspace.scan()
        await settle()
        #expect(await source.connectionRequests == 1)

        // It quit: a new process at that route gets a connection at the first scan.
        await source.setListening([])
        await workspace.scan()
        #expect(workspace.unresponsiveRoutes.routes.isEmpty)
        await source.setListening([app.route])
        await workspace.scan()
        #expect(await eventually { await source.connectionRequests == 2 })
    }

    /// Quitting while a connection is being set up (an adb forward on its way): the sources
    /// release what they made only after it, so nothing is left behind.
    @Test func stoppingWaitsForConnectionsBeingOpenedBeforeReleasing() async throws {
        let app = try await FakeApp(.answers)
        defer { Task { await app.stop() } }
        let source = FakeSource()
        await source.setListening([app.route])
        await source.holdConnections()
        let workspace = Workspace(mocks: MockStore(fileURL: nil), sources: [source])

        await workspace.scan()
        await source.untilAConnectionIsHeld()
        let stopping = Task { await workspace.stop() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await source.log.isEmpty, "Released before the connection being opened was done")

        await source.letConnectionsThrough()
        await stopping.value
        #expect(await source.log == ["connect \(app.route.port)", "release"])
        // And the late connection didn't become a session.
        #expect(workspace.sessions.isEmpty)

        // A stopped workspace opens nothing more.
        await workspace.scan()
        await settle()
        #expect(await source.connectionRequests == 1)
    }
}

private extension AppRoute {
    var port: UInt16 {
        if case .loopback(let port) = self { port } else { 0 }
    }
}
