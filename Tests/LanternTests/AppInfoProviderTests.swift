//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import Testing
@testable import Lantern

@Suite("App info")
struct AppInfoProviderTests {
    @Test @MainActor
    func tellsTheHostWhichPlatformTheAppRunsOn() {
        let info = AppInfoProvider.current(sessionID: UUID(), plugins: [.defaults])
        // `swift test` runs on the Mac.
        #expect(info.platform == .macOS)
        #expect(info.protocolVersion == LanternService.protocolVersion)
    }
}
