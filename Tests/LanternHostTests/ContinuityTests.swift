//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Testing

@Suite("Carrying on after a change")
struct ContinuityTests {
    private func info(device: String = "iPhone 17", udid: String? = "A", system: String = "iOS") -> AppInfo {
        AppInfo(
            sessionID: UUID(), appName: "Brew", bundleID: "coffee.brew", appVersion: "1", buildNumber: "1", deviceName: device,
            deviceModel: "", systemName: system, systemVersion: "26", isSimulator: udid != nil, launchDate: .now, sandboxPath: "",
            sdkVersion: "0.7.0", protocolVersion: 2, plugins: [], icon: nil, simulatorUDID: udid
        )
    }

    @Test func aRelaunchIsTheSameAppOnTheSameDevice() {
        #expect(info().isRelaunch(of: info(), previousHasEnded: false), "iOS runs one copy: the old connection just hasn't closed yet")
        #expect(!info().isRelaunch(of: info(udid: "B"), previousHasEnded: true), "another Simulator with the same name")
        #expect(info(udid: nil).isRelaunch(of: info(udid: nil), previousHasEnded: true))
        #expect(!info(device: "iPad", udid: nil).isRelaunch(of: info(udid: nil), previousHasEnded: true))
        let mac = info(udid: nil, system: "macOS")
        #expect(!info(udid: nil, system: "macOS").isRelaunch(of: mac, previousHasEnded: false), "a second copy running beside the first")
        #expect(info(udid: nil, system: "macOS").isRelaunch(of: mac, previousHasEnded: true))
        #expect(!mac.isRelaunch(of: mac, previousHasEnded: true), "the same launch, reconnected")
    }

    private func result(_ rows: [[SQLValue]], columns: [String] = ["id", "status"]) -> QueryResult {
        QueryResult(id: UUID(), path: "a", columns: columns, rows: rows, hasMoreRows: false, duration: 0)
    }

    @Test func aSelectedRowIsFollowedByItsKey() {
        let before = result([[.integer(1), .text("new")], [.integer(2), .text("new")]])
        let after = result([[.integer(3), .text("new")], [.integer(1), .text("new")], [.integer(2), .text("paid")]])
        #expect(after.position(ofRow: 1, in: before, keyColumns: ["id"]) == 2, "moved down and changed")
        #expect(after.position(ofRow: 0, in: before, keyColumns: []) == 1, "found by its values")
        #expect(after.position(ofRow: 1, in: before, keyColumns: []) == nil, "changed, and nothing says which row it was")
        #expect(after.position(ofRow: 1, in: before, keyColumns: ["rowid"]) == nil, "the key isn't among the columns")
        #expect(result([]).position(ofRow: 0, in: before, keyColumns: ["id"]) == nil)
        #expect(result([[.integer(1)]], columns: ["id"]).position(ofRow: 0, in: before, keyColumns: ["id"]) == nil)
    }

    @Test func secondsTakeAPointOrAComma() throws {
        #expect(try SecondsFormat().parse("1.5") == 1.5)
        #expect(try SecondsFormat().parse(" 1,5 ") == 1.5)
        #expect(throws: (any Error).self) { try SecondsFormat().parse("soon") }
        #expect(SecondsFormat().format(2) == "2")
        #expect(SecondsFormat().format(0.256) == "0.26")
    }
}
