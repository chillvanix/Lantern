//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

#if DEBUG
import AppKit
import LanternHost
import LanternKit
import SwiftUI

/// `Lantern -snapshot <tool|welcome|readme|readme-mocks|mockeditor|simulator|sidebar> <out.png> [dark|light] [select]` renders the whole
/// window for the demo session into a PNG, offscreen, and exits. `select` preselects the
/// first row so inspectors show. Used to check layouts and to produce README images
/// without touching the screen.
enum Snapshot {
    struct Request {
        let target: String
        let output: URL
        let scheme: ColorScheme
        let selectsFirstRow: Bool
    }

    static var request: Request? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-snapshot"), arguments.count > index + 2 else { return nil }
        let rest = arguments.dropFirst(index + 3)
        return Request(
            target: arguments[index + 1],
            output: URL(filePath: arguments[index + 2]),
            scheme: rest.contains("light") ? .light : .dark,
            selectsFirstRow: rest.contains("select")
        )
    }

    @MainActor
    static func renderIfRequested() {
        guard let request else { return }
        NSApplication.shared.setActivationPolicy(.prohibited) // no Dock icon, no focus steal
        NSApplication.shared.appearance = NSAppearance(named: request.scheme == .dark ? .darkAqua : .aqua)

        // Never the user's saved rules: snapshots show (and may change) only these.
        let workspace = Workspace(mocks: MockStore(fileURL: nil))
        if request.target != "welcome" && request.target != "simulator" {
            workspace.openDemo()
            workspace.selectedSession?.tool = Tool(rawValue: request.target) ?? .overview
        }
        if request.target == "readme" { return renderReadmeImage(workspace, request) }
        if request.target == "sidebar" { workspace.showUninspectedAppForSnapshot() }
        if let session = workspace.selectedSession, request.target.contains("mock") {
            seedMocks(workspace.mocks, for: session.bundleID)
        }

        // `simulator`: the Inspect a Simulator App sheet on its own, listing real booted Simulators.
        // `mockeditor`: the editor of a mock rule. `readme-mocks`: the Mocks tool alone, for the README.
        let sheetSizes = ["simulator": NSSize(width: 560, height: 520), "readme-mocks": NSSize(width: 720, height: 300),
                          "mockeditor": NSSize(width: 640, height: 680), "sidebar": NSSize(width: 280, height: 560)]
        let isSheet = sheetSizes[request.target] != nil
        let root = Group {
            switch request.target {
            case "simulator": SimulatorAppsView()
            // The sidebar alone: inside the split view its vibrant rows draw nothing offscreen.
            case "sidebar": SidebarView().background(Color(nsColor: .windowBackgroundColor))
            case "readme-mocks": workspace.selectedSession.map { MocksView(session: $0).frame(width: 720, height: 300) }
            case "mockeditor":
                workspace.selectedSession.map { MockEditorView(rule: $0.mocks[0], isNew: false) { _ in } }
            default: ContentView()
            }
        }
        .environment(workspace)
        .environment(Updater())
        .environment(\.snapshotSelectsFirstRow, request.selectsFirstRow)

        let size = sheetSizes[request.target] ?? NSSize(width: 1320, height: 820)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.titlebarAppearsTransparent = false
        window.toolbarStyle = .unified
        window.contentViewController = NSHostingController(rootView: root)
        window.setContentSize(size)

        // Let SwiftUI settle (demo data arrives after short delays), then capture.
        let deadline = Date.now.addingTimeInterval(isSheet ? 4 : 3)
        while Date.now < deadline {
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.05))
            window.displayIfNeeded()
        }
        guard let frameView = window.contentView?.superview,
              let bitmap = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else {
            print("Snapshot failed")
            exit(1)
        }
        frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: request.output)
        print("Wrote \(request.output.path)")
        exit(0)
    }

    private static func seedMocks(_ store: MockStore, for bundleID: String) {
        let json = [HTTPHeader(name: "Content-Type", value: "application/json")]
        store.save(MockRule(name: "Empty cart", method: "GET", urlPattern: "https://api.brew.coffee/v2/cart", headers: json,
                            body: Data(#"{"items":[],"total":{"amount":0,"currency":"UAH"}}"#.utf8)), for: bundleID)
        store.save(MockRule(method: "POST", urlPattern: "https://api.brew.coffee/v2/orders", statusCode: 503, headers: json,
                            body: Data(#"{"error":"Baristas are on strike"}"#.utf8), delay: 2), for: bundleID)
        store.save(MockRule(isEnabled: false, name: "Slow menu", urlPattern: "https://api.brew.coffee/v2/menu*", headers: json,
                            body: Data(#"{"drinks":["Flat White","Cortado"]}"#.utf8), delay: 4.5), for: bundleID)
    }

    /// `readme`: just the Overview content, without window chrome, at 2x — the README image.
    @MainActor
    private static func renderReadmeImage(_ workspace: Workspace, _ request: Request) {
        workspace.openDemo()
        let deadline = Date.now.addingTimeInterval(1.5)
        while Date.now < deadline { RunLoop.main.run(until: Date.now.addingTimeInterval(0.05)) }
        guard let session = workspace.selectedSession else { print("No demo session"); exit(1) }

        let content = OverviewContent(session: session)
            .padding(20)
            .frame(width: 1100)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(workspace)
            .environment(\.colorScheme, request.scheme)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            print("Snapshot failed")
            exit(1)
        }
        try? png.write(to: request.output)
        print("Wrote \(request.output.path)")
        exit(0)
    }
}

extension EnvironmentValues {
    /// Snapshot hook: tool views select their first row on appear, so inspectors render.
    @Entry var snapshotSelectsFirstRow = false
}
#endif
