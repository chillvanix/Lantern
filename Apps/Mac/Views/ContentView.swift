//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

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
        .sheet(isPresented: $workspace.isShowingSimulatorApps) {
            SimulatorAppsView()
        }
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
                         : "Add `.\(session.tool.rawValue)` to `features` in `Lantern.start(…)` to turn it on.")
                }
            } else {
            switch session.tool {
            case .overview: OverviewView(session: session)
            case .defaults: DefaultsView(session: session)
            case .network: NetworkView(session: session)
            case .logs: LogsView(session: session)
            case .files: FilesView(session: session)
            case .database: DatabaseView(session: session)
            case .push: PushView(session: session)
            }
            }
        }
        .navigationTitle(session.appName)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Tool", selection: $session.tool) {
                    ForEach(Tool.allCases) { tool in
                        Label(tool.title, systemImage: tool.systemImage).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .labelStyle(.titleAndIcon)
                .fixedSize()
            }
        }
    }

    private var subtitle: String {
        let device = [session.deviceName, session.systemDescription].filter { !$0.isEmpty }.joined(separator: " · ")
        return session.status.isDisconnected ? "\(device) — disconnected" : device
    }
}
