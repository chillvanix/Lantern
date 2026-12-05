//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import SwiftUI

@main
struct LanternApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var workspace = Workspace()
    @State private var mcpHost = MCPHost()

    private static var isHostingTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    init() {
        #if DEBUG
        Snapshot.renderIfRequested()
        #endif
    }

    var body: some Scene {
        Window("Lantern", id: "main") {
            ContentView()
                .environment(workspace)
                .frame(minWidth: 1040, minHeight: 600)
                .task {
                    // Unit tests run inside this app and make workspaces of their own.
                    guard !Self.isHostingTests else { return }
                    delegate.workspace = workspace
                    workspace.start()
                    mcpHost.start(serving: workspace)
                }
        }
        .defaultSize(width: 1320, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            InspectorCommands()
            CommandGroup(after: .newItem) {
                Button("Inspect Simulator App…") { workspace.isShowingSimulatorApps = true }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                Button("Inspect Android App…") { workspace.isShowingAndroidApps = true }
                    .keyboardShortcut("l", modifiers: [.command, .shift, .option])
                Button("Open Demo App") { workspace.openDemo() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Open Android Demo App") { workspace.openDemo(platform: .android) }
                    .keyboardShortcut("d", modifiers: [.command, .shift, .option])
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
                Button("Copy MCP Setup Command for Claude Code") { Pasteboard.copy(MCPHost.claudeSetupCommand) }
                if let failure = mcpHost.failure {
                    // A menu's text item is shown disabled: a status line, not an action.
                    Text("Agents can't connect: \(failure)")
                }
            }
        }

        Settings {
            SettingsView()
        }
    }
}
