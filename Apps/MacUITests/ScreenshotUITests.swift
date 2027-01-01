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
        continueAfterFailure = false
        let titles = ["overview": "Overview", "network": "Network", "mocks": "Mocks", "logs": "Logs", "defaults": "Defaults",
                      "files": "Files", "database": "Database", "push": "Push"]
        for appearance in ["light", "dark"] {
            let app = XCUIApplication.isolatedLantern
            app.launchArguments = ["-isolated", "-isolatedAppearance", appearance]
            app.launch()
            // The demo app's requests, logs and failures arrive over its first seconds.
            let network = app.descendants(matching: .any)["sidebar.tool.network"].firstMatch
            let failed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS 'failed'"), object: network)
            XCTAssertEqual(XCTWaiter().wait(for: [failed], timeout: 15), .completed)

            for tool in ["overview", "network", "mocks", "logs", "defaults", "files", "database", "push"] {
                let row = app.descendants(matching: .any)["sidebar.tool.\(tool)"].firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 10))
                row.click()
                let window = app.windows.firstMatch
                let titled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title BEGINSWITH %@", "\(titles[tool] ?? "") –"), object: window)
                XCTAssertEqual(XCTWaiter().wait(for: [titled], timeout: 5), .completed)
                let shot = XCTAttachment(screenshot: window.screenshot())
                shot.name = "\(appearance)-\(tool)"
                shot.lifetime = .keepAlways
                add(shot)
            }
            // A nested value in the defaults inspector's tree, where long keys and values used
            // to wrap and get cut off.
            app.descendants(matching: .any)["sidebar.tool.defaults"].firstMatch.click()
            let links = app.staticTexts["news.recentLinks"].firstMatch
            XCTAssertTrue(links.waitForExistence(timeout: 5))
            links.click()
            let tree = app.radioButtons["Tree"].firstMatch
            XCTAssertTrue(tree.waitForExistence(timeout: 5))
            tree.click()
            // Option-click opens a node and everything under it.
            for triangle in app.disclosureTriangles.allElementsBoundByIndex.reversed() where triangle.isHittable {
                XCUIElement.perform(withKeyModifiers: .option) { triangle.click() }
            }
            let treeShot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            treeShot.name = "\(appearance)-defaults-tree"
            treeShot.lifetime = .keepAlways
            add(treeShot)
            app.terminate()
        }
    }
}
