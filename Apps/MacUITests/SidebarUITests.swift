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
        for (tool, title) in [("network", "Network"), ("mocks", "Mocks"), ("logs", "Logs"), ("database", "Database"), ("overview", "Overview")] {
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
        XCTAssertTrue(isHighlighted("network", in: app), "The sidebar highlights the tool ⌘3 opened")
        app.typeKey("1", modifierFlags: .command)
        expectWindowTitle("Overview", in: app)
        XCTAssertTrue(isHighlighted("overview", in: app))
    }

    @MainActor
    func testFailedRequestsShowOnTheNetworkRow() {
        let app = launchIsolated()
        // The demo app's two failures arrive over its first seconds.
        let failed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS 'failed'"), object: toolRow("network", in: app))
        XCTAssertEqual(XCTWaiter().wait(for: [failed], timeout: 15), .completed, "Network's row shows the failed requests")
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
        XCTAssertTrue(isHighlighted("logs", in: app))
    }

    @MainActor
    func testEveryToolGivesTheWindowItsTitle() {
        let app = launchIsolated()
        let titles = ["overview": "Overview", "defaults": "Defaults", "network": "Network", "mocks": "Mocks", "logs": "Logs",
                      "files": "Files", "database": "Database", "push": "Push"]
        for (tool, title) in titles.sorted(by: { $0.key < $1.key }) {
            toolRow(tool, in: app).click()
            expectWindowTitle(title, in: app)
        }
    }

    @MainActor
    func testSimulatorAppsOpenFromTheToolbarAndTheMenu() {
        let app = launchIsolated()
        let button = app.descendants(matching: .any)["toolbar.simulatorApps"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "The toolbar has the Simulator apps button")
        button.click()
        let title = app.staticTexts["Inspect a Simulator App"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "The button opens the Simulator apps")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "simulator-apps"
        shot.lifetime = .keepAlways
        add(shot)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        app.menuBars.menuItems["Inspect Simulator App…"].firstMatch.click()
        XCTAssertTrue(title.waitForExistence(timeout: 5), "The menu item opens them too")
    }

    @MainActor
    func testTheBrowsedDatabaseTableStaysHighlighted() {
        let app = launchIsolated()
        toolRow("database", in: app).click()
        let drinks = app.staticTexts["drinks"].firstMatch
        XCTAssertTrue(drinks.waitForExistence(timeout: 10), "The demo database lists its tables")
        drinks.click()
        XCTAssertTrue(isRowSelected(containing: "drinks", in: app), "The table being browsed is highlighted")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "database-selected-table"
        shot.lifetime = .keepAlways
        add(shot)
        // The arrow keys move to the next table and browse it.
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(isRowSelected(containing: "loyalty_events", in: app), "↓ moves to the next table")
    }

    // MARK: - Helpers

    @MainActor
    private func isRowSelected(containing text: String, in app: XCUIApplication) -> Bool {
        let label = NSPredicate(format: "label == %@ OR value == %@", text, text)
        for rows in [app.outlineRows, app.tableRows] {
            let row = rows.containing(label).firstMatch
            if row.waitForExistence(timeout: 3) {
                let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: row)
                return XCTWaiter().wait(for: [selected], timeout: 3) == .completed
            }
        }
        return false
    }

    @MainActor
    private func launchIsolated() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication.isolatedLantern
        app.launchArguments = ["-isolated"]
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

    /// Selection belongs to the list's row, which holds the tool's element.
    @MainActor
    private func isHighlighted(_ tool: String, in app: XCUIApplication) -> Bool {
        let row = app.outlines.firstMatch.outlineRows.containing(NSPredicate(format: "identifier == %@", "sidebar.tool.\(tool)")).firstMatch
        return row.waitForExistence(timeout: 5) && row.isSelected
    }

    @MainActor
    private func expectWindowTitle(_ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch
        // The window's accessibility title carries the subtitle too: "Network – Brew · iPhone 17 Pro".
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title == %@ OR title BEGINSWITH %@", title, "\(title) –"), object: window)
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
