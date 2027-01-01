//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternHost
import SwiftUI

@main
struct LanternApp: App {
    @State private var workspace = Workspace(mocks: Workspace.isIsolated ? MockStore(fileURL: nil) : MockStore())
    @State private var mcpHost = MCPHost()
    @State private var updater = Updater()

    init() {
        // `-isolatedAppearance light|dark`: screenshots in either appearance, whatever this Mac uses.
        if Workspace.isIsolated, let appearance = UserDefaults.standard.string(forKey: "isolatedAppearance") {
            NSApplication.shared.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        }
        #if DEBUG
        Snapshot.renderIfRequested()
        #endif
    }

    var body: some Scene {
        Window("Lantern", id: "main") {
            ContentView()
                .environment(workspace)
                .environment(updater)
                .frame(minWidth: 1040, minHeight: 600)
                .task {
                    workspace.start()
                    if !Workspace.isIsolated { mcpHost.start(serving: workspace) }
                    updater.start()
                }
                .updateAlerts(updater)
        }
        .defaultSize(width: 1320, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkFromMenu() }
                Toggle("Check for Updates Automatically", isOn: $updater.checksAutomatically)
            }
            SidebarCommands()
            InspectorCommands()
            CommandGroup(after: .newItem) {
                Button("Inspect Simulator App…") { workspace.showSimulatorApps() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                Button("Open Demo App") { workspace.openDemo() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
            }
            CommandGroup(after: .textEditing) {
                Button("Find") { FindCommand.perform() }
                    .keyboardShortcut("f")
            }
            CommandMenu("Session") {
                ForEach(Tool.allCases) { tool in
                    Button(tool.title) { workspace.selectedSession?.tool = tool }
                        .keyboardShortcut(KeyEquivalent(Character(String(Tool.allCases.firstIndex(of: tool)! + 1))))
                        .disabled(workspace.selectedSession == nil)
                }
                Divider()
                Button("Clear Network Log") { workspace.selectedSession?.clearNetwork() }
                    .keyboardShortcut("k", modifiers: [.command])
                    .disabled(workspace.selectedSession == nil)
                Button("Clear Console") { workspace.selectedSession?.clearLogs() }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                    .disabled(workspace.selectedSession == nil)
                Divider()
                Button("Remove Disconnected Sessions") { workspace.removeDisconnected() }
                    .disabled(workspace.recentSessions.isEmpty)
            }
            CommandGroup(after: .help) {
                // Agents reach Lantern through the bundled bridge; see docs/mcp.md.
                if let reason = MCPHost.setupUnavailable {
                    Text(reason)
                } else {
                    Button("Copy MCP Setup Command for Claude Code") { Pasteboard.copy(MCPHost.claudeSetupCommand) }
                }
                if let failure = mcpHost.failure {
                    // A menu's text item is shown disabled: a status line, not an action.
                    Text("Agents can't connect: \(failure)")
                }
            }
        }
    }
}
