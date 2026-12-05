//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost

/// Presses an Android app's buttons the way a person would, through adb.
///
/// The session test needs the app to *do* something — make a request, write a log line —
/// so that it can check the Mac receives it. Driving the real screen keeps the demo free of
/// test hooks: it stays an ordinary app that knows nothing about Lantern or this test.
///
/// A button is found by its label in `uiautomator dump`, scrolled to if it is off screen,
/// and tapped in its middle with `input tap`.
nonisolated struct AndroidScreen {
    enum Failure: Error, CustomStringConvertible {
        case buttonNotFound(String)
        case unreadableHierarchy(String)
        case noLauncherActivity(String)

        var description: String {
            switch self {
            case .buttonNotFound(let title): "No “\(title)” on the screen, even after scrolling"
            case .unreadableHierarchy(let output): "uiautomator printed no hierarchy: \(output.prefix(200))"
            case .noLauncherActivity(let package): "\(package) has no launcher activity; is it installed?"
            }
        }
    }

    let adb: URL
    let serial: String
    /// Only this app's nodes count, so a dialog or the launcher can't be tapped by mistake.
    let package: String
    private let runner = ProcessCommandRunner()

    /// Opens the app, or brings its task back to the foreground if it is already running.
    ///
    /// Another test on the same device (or a person) may have left a different app in front,
    /// and Android freezes apps in the background. The launcher activity is asked of the
    /// package manager, so the test needs no activity name.
    func bringToFront() async throws {
        let resolved = try await run([
            "shell", "cmd", "package", "resolve-activity", "--brief",
            "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", package,
        ])
        // `--brief` prints the match's details, then the component on the last line.
        let component = resolved.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        guard component.hasPrefix(package + "/") else { throw Failure.noLauncherActivity(package) }
        try await shell("am", "start", "-W", "-n", component)
    }

    /// Scrolls the app's list until a node labelled `title` is in reach, then taps it.
    ///
    /// A node on screen but near an edge is scrolled towards the middle. One that isn't on
    /// screen is looked for further down first; once a swipe no longer changes the screen
    /// (the end of the list), the search turns and goes back up.
    func press(_ title: String) async throws {
        var searchesDown = true
        var previous: UIHierarchy?
        for _ in 0..<Self.scrollLimit {
            let hierarchy = try await dump()
            // Near an edge, a swipe that moved nothing means the list is at its end: the node
            // won't come any closer, and is tapped where it is.
            let listDidNotMove = hierarchy == previous
            switch hierarchy.location(ofText: title, in: package) {
            case .reachable(let x, let y):
                return try await tap(x: x, y: y)
            case .nearTheTop(let x, let y):
                if listDidNotMove { return try await tap(x: x, y: y) }
                try await scroll(down: false, screen: hierarchy.screen)
            case .nearTheBottom(let x, let y):
                if listDidNotMove { return try await tap(x: x, y: y) }
                try await scroll(down: true, screen: hierarchy.screen)
            case .offScreen:
                if listDidNotMove { searchesDown.toggle() }
                try await scroll(down: searchesDown, screen: hierarchy.screen)
            }
            previous = hierarchy
        }
        throw Failure.buttonNotFound(title)
    }

    /// Android allows one UI automation client at a time, and a second `uiautomator` started
    /// meanwhile (another test on a shared emulator) is killed, so a failed dump is retried.
    private func dump() async throws -> UIHierarchy {
        var output = ""
        for attempt in 1...Self.dumpAttempts {
            output = try await run(["exec-out", "uiautomator", "dump", "/dev/stdout"])
            if let hierarchy = UIHierarchy(xml: output) { return hierarchy }
            if attempt < Self.dumpAttempts { try await Task.sleep(for: .seconds(1)) }
        }
        throw Failure.unreadableHierarchy(output)
    }

    private func tap(x: Int, y: Int) async throws {
        try await shell("input", "tap", "\(x)", "\(y)")
    }

    /// A slow swipe over a third of the screen, which scrolls without flinging, so a row that
    /// was under one edge lands in the reachable band instead of past the other edge.
    private func scroll(down: Bool, screen: UIHierarchy.Bounds) async throws {
        let x = screen.midX
        let low = screen.top + screen.height * 2 / 3
        let high = screen.top + screen.height / 3
        let (start, end) = down ? (low, high) : (high, low)
        try await shell("input", "swipe", "\(x)", "\(start)", "\(x)", "\(end)", "400")
        // The list settles before the next dump, or the dump shows it mid-scroll.
        try await Task.sleep(for: .milliseconds(400))
    }

    private func shell(_ arguments: String...) async throws {
        _ = try await run(["shell"] + arguments)
    }

    private func run(_ arguments: [String]) async throws -> String {
        let result = try await runner.run(adb, arguments: ["-s", serial] + arguments, timeout: .seconds(20))
        guard result.status == 0 else {
            throw ADB.Failure.failed(command: arguments.joined(separator: " "), status: result.status, message: result.error)
        }
        return result.output
    }

    /// Enough swipes to go through the demo's whole list, down and back up.
    private static let scrollLimit = 24
    private static let dumpAttempts = 5
}

/// What `uiautomator dump` printed: every node's label, app and place on screen.
nonisolated struct UIHierarchy: Equatable {
    struct Bounds: Equatable {
        var left, top, right, bottom: Int

        var width: Int { right - left }
        var height: Int { bottom - top }
        var midX: Int { left + width / 2 }
        var midY: Int { top + height / 2 }

        /// Parses uiautomator's `[left,top][right,bottom]`.
        init?(_ text: String) {
            let numbers = text.split(whereSeparator: { !$0.isNumber && $0 != "-" }).compactMap { Int($0) }
            guard numbers.count == 4 else { return nil }
            (left, top, right, bottom) = (numbers[0], numbers[1], numbers[2], numbers[3])
        }

        init(left: Int, top: Int, right: Int, bottom: Int) {
            (self.left, self.top, self.right, self.bottom) = (left, top, right, bottom)
        }
    }

    struct Node: Equatable {
        var text: String
        var package: String
        var bounds: Bounds
    }

    let nodes: [Node]
    /// The first node's bounds: the whole window.
    let screen: Bounds

    /// Reads the XML up to `</hierarchy>`; uiautomator prints a status line after it.
    init?(xml: String) {
        guard let end = xml.range(of: "</hierarchy>") else { return nil }
        let collector = NodeCollector()
        let parser = XMLParser(data: Data(xml[..<end.upperBound].utf8))
        parser.delegate = collector
        guard parser.parse(), let first = collector.nodes.first else { return nil }
        nodes = collector.nodes
        screen = first.bounds
    }

    /// Where a node is, as far as a tap is concerned.
    enum Location: Equatable {
        /// In the middle band of the screen: a tap at this point lands on it.
        case reachable(x: Int, y: Int)
        /// On screen, but where the status bar or the app bar may cover it.
        case nearTheTop(x: Int, y: Int)
        /// On screen, but where the navigation bar may cover it or the edge clips it.
        case nearTheBottom(x: Int, y: Int)
        case offScreen
    }

    /// Where the node labelled `text` in `package` is, and its middle.
    ///
    /// Bars draw over a list's first and last visible rows, and uiautomator still reports
    /// the rows under them, where a tap would reach the bar instead. Only the middle band
    /// of the screen therefore counts as reachable.
    func location(ofText text: String, in package: String) -> Location {
        let node = nodes.first { $0.text == text && $0.package == package && $0.bounds.height > 0 }
        guard let bounds = node?.bounds else { return .offScreen }
        let (x, y) = (bounds.midX, bounds.midY)
        if bounds.top < screen.top + screen.height / 5 { return .nearTheTop(x: x, y: y) }
        if bounds.bottom > screen.top + screen.height * 4 / 5 { return .nearTheBottom(x: x, y: y) }
        return .reachable(x: x, y: y)
    }

    private final class NodeCollector: NSObject, XMLParserDelegate {
        var nodes: [Node] = []

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String] = [:]
        ) {
            guard elementName == "node", let bounds = attributes["bounds"].flatMap(Bounds.init) else { return }
            nodes.append(Node(text: attributes["text"] ?? "", package: attributes["package"] ?? "", bounds: bounds))
        }
    }
}
