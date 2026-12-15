//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import XCTest

/// The Mac app as a person uses it: the sidebar, the keyboard, the window title. Each test runs
/// an `-isolated` Lantern with only the demo app, so a Lantern already open on this Mac keeps
/// its apps, its agent socket and its mock rules. XCUITest has no Swift Testing support yet.
final class SidebarUITests: XCTestCase {
    @MainActor
    func testPickingAToolInTheSidebarOpensIt() {
        let app = launchIsolated()
        for (tool, title) in [("network", "Network"), ("logs", "Logs"), ("database", "Database"), ("overview", "Overview")] {
            toolRow(tool, in: app).click()
            expectWindowTitle(title, in: app)
        }
    }

    @MainActor
    func testCommandNumberPicksTheToolAndTheSidebarFollows() {
        let app = launchIsolated()
        toolRow("overview", in: app).click()
        app.typeKey("3", modifierFlags: .command)
        expectWindowTitle("Network", in: app)
        XCTAssertTrue(toolRow("network", in: app).isSelected, "The sidebar highlights the tool ⌘3 opened")
        app.typeKey("1", modifierFlags: .command)
        expectWindowTitle("Overview", in: app)
        XCTAssertTrue(toolRow("overview", in: app).isSelected)
    }

    @MainActor
    func testFailedRequestsShowOnTheNetworkRow() {
        let app = launchIsolated()
        // The demo app's two failures arrive over its first seconds.
        let badge = app.descendants(matching: .any)["sidebar.network.failures"].firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 15), "Network's row shows the failed requests")
    }

    @MainActor
    func testClickingEmptySidebarSpaceKeepsTheAppOpen() {
        let app = launchIsolated()
        toolRow("logs", in: app).click()
        expectWindowTitle("Logs", in: app)
        // Well below the last row: the list's empty space.
        toolRow("push", in: app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: 160)).click()
        expectWindowTitle("Logs", in: app)
        XCTAssertTrue(toolRow("logs", in: app).isSelected)
    }

    @MainActor
    func testEveryToolGivesTheWindowItsTitle() {
        let app = launchIsolated()
        let titles = ["overview": "Overview", "defaults": "Defaults", "network": "Network", "logs": "Logs",
                      "files": "Files", "database": "Database", "push": "Push"]
        for (tool, title) in titles.sorted(by: { $0.key < $1.key }) {
            toolRow(tool, in: app).click()
            expectWindowTitle(title, in: app)
        }
    }

    // MARK: - Helpers

    @MainActor
    private func launchIsolated() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication.isolatedLantern
        app.launchArguments = ["-isolated", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        addTeardownBlock { @MainActor in app.terminate() }
        return app
    }

    @MainActor
    private func toolRow(_ tool: String, in app: XCUIApplication) -> XCUIElement {
        let row = app.descendants(matching: .any)["sidebar.tool.\(tool)"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The sidebar lists \(tool)")
        return row
    }

    @MainActor
    private func expectWindowTitle(_ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title == %@", title), object: window)
        let result = XCTWaiter().wait(for: [expectation], timeout: 5)
        XCTAssertEqual(result, .completed, "Window title is \(window.title), expected \(title)", file: file, line: line)
    }
}

extension XCUIApplication {
    /// Lantern built with `LANTERN_BUNDLE_ID_SUFFIX=.isolated`, asked for by that bundle ID:
    /// XCUITest quits any running copy of the app it launches, and a plain build would be the
    /// Lantern in use on this Mac. Built without the suffix, the tests fail to launch instead.
    static var isolatedLantern: XCUIApplication { XCUIApplication(bundleIdentifier: "dev.lantern.mac.isolated") }
}
