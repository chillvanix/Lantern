//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import XCTest

/// Screenshots of the real window, sidebar and Liquid Glass included (offscreen snapshots can't
/// draw those), in both appearances. They're kept in the test result: export them with
/// `xcrun xcresulttool export attachments`.
final class ScreenshotUITests: XCTestCase {
    @MainActor
    func testScreenshotsInLightAndDark() {
        for appearance in ["Light", "Dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["-isolated", "-ApplePersistenceIgnoreState", "YES", "-AppleInterfaceStyle", appearance]
            app.launch()
            // Let the demo app's requests, logs and failures arrive.
            _ = app.descendants(matching: .any)["sidebar.network.failures"].waitForExistence(timeout: 15)

            for tool in ["overview", "network", "logs", "defaults", "files", "database", "push"] {
                let row = app.descendants(matching: .any)["sidebar.tool.\(tool)"].firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 10))
                row.click()
                // A moment for the tool's content and inspector to settle.
                _ = app.windows.firstMatch.waitForExistence(timeout: 2)
                Thread.sleep(forTimeInterval: 1.5)
                let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
                shot.name = "\(appearance)-\(tool)"
                shot.lifetime = .keepAlways
                add(shot)
            }
            app.terminate()
        }
    }
}
