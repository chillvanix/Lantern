//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Testing

@Suite("The part of a log that's shown")
struct LogWindowTests {
    private func entries(_ range: Range<Int>) -> [LogEntry] {
        range.map {
            LogEntry(date: Date(timeIntervalSince1970: Double($0)), level: .info, subsystem: "", category: "", message: "\($0)", origin: .lantern)
        }
    }

    @Test func followsTheNewest() {
        let window = LogWindow()
        #expect(window.shown(of: entries(0..<10)).count == 10)
        #expect(window.shown(of: entries(0..<5_000)).first?.message == "3000")
        #expect(window.shown(of: []).isEmpty)
    }

    @Test func heldItStaysWhereItIs() {
        var window = LogWindow()
        window.hold(entries(0..<5_000))
        #expect(window.shown(of: entries(0..<6_000)).first?.message == "3000")
        // The store dropped the entry it started at.
        #expect(window.shown(of: entries(3_500..<6_000)).first?.message == "3500")
        window.follow()
        #expect(window.shown(of: entries(0..<6_000)).first?.message == "4000")
    }

    @Test func earlierEntriesStayToo() {
        var window = LogWindow()
        window.hold(entries(0..<5_000))
        window.showEarlier(of: entries(0..<5_500))
        #expect(window.shown(of: entries(0..<5_500)).first?.message == "1000")
        #expect(window.shown(of: entries(0..<9_000)).first?.message == "1000")
        window.showEarlier(of: entries(0..<9_000))
        #expect(window.shown(of: entries(0..<9_000)).first?.message == "0")
    }
}
