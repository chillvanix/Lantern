//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternHost
import SwiftUI

struct ContentView: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        @Bindable var workspace = workspace
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 360)
        } detail: {
            if let session = workspace.selectedSession {
                SessionView(session: session)
                    .id(session.id)
            } else {
                WelcomeView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) { SimulatorAppsButton() }
        }
        // ⇧⌘L, the welcome screen and the empty sidebar: a sheet, which shows whether or not the
        // toolbar (and the button's popover with it) is on screen.
        .sheet(isPresented: Binding(
            get: { workspace.simulatorApps == .sheet },
            set: { if !$0, workspace.simulatorApps == .sheet { workspace.simulatorApps = nil } }
        )) {
            SimulatorAppsView()
        }
        .sheet(item: $workspace.mockDraft) { draft in
            MockEditorView(rule: draft.rule, isNew: draft.isNew) { workspace.saveMock($0, for: draft.bundleID) }
        }
        .errorAlert($workspace.actionError)
    }
}

struct SessionView: View {
    @Bindable var session: Session

    var body: some View {
        Group {
            if !session.supports(session.tool) {
                ContentUnavailableView {
                    Label("\(session.tool.title) Is Off in This App", systemImage: session.tool.systemImage)
                } description: {
                    Text(session.tool == .database
                         ? "Update the app's Lantern SDK to 0.6 or later, and keep `.database` in `features`. Apps in a Simulator need neither."
                         : "Add `.\(session.tool.plugin?.rawValue ?? "")` to `features` in `Lantern.start(…)` to turn it on.")
                }
            } else {
            switch session.tool {
            case .overview: OverviewView(session: session)
            case .defaults: DefaultsView(session: session)
            case .network: NetworkView(session: session)
            case .mocks: MocksView(session: session)
            case .logs: LogsView(session: session)
            case .files: FilesView(session: session)
            case .database: DatabaseView(session: session)
            case .push: PushView(session: session)
            }
            }
        }
        // The tool is picked in the sidebar; the title says which one is open and for which app.
        .navigationTitle(session.tool.title)
        .navigationSubtitle(subtitle)
        .errorAlert($session.actionError)
    }

    private var subtitle: String {
        let app = [session.appName, session.deviceName, session.systemDescription].filter { !$0.isEmpty }.joined(separator: " · ")
        return session.status.isDisconnected ? "\(app) — disconnected" : app
    }
}

private extension View {
    /// Tells what couldn't be done, then clears it.
    func errorAlert(_ message: Binding<String?>) -> some View {
        alert(
            "Something Went Wrong",
            isPresented: Binding { message.wrappedValue != nil } set: { if !$0 { message.wrappedValue = nil } },
            presenting: message.wrappedValue
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: {
            Text($0)
        }
    }
}

/// The Simulator apps, one click from every screen: a popover under its toolbar button.
private struct SimulatorAppsButton: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Button {
            workspace.toggleSimulatorAppsPopover()
        } label: {
            Label("Inspect Simulator App", systemImage: "iphone.badge.play")
        }
        .help("Inspect an app in a Simulator, without the SDK (⇧⌘L)")
        .accessibilityIdentifier("toolbar.simulatorApps")
        .popover(isPresented: Binding(
            get: { workspace.simulatorApps == .popover },
            set: { if !$0, workspace.simulatorApps == .popover { workspace.simulatorApps = nil } }
        ), arrowEdge: .bottom) {
            SimulatorAppsView()
        }
    }
}
