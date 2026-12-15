//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternKit
import SwiftUI

/// What a sidebar row selects: an app, or one of the selected app's tools.
private enum SidebarItem: Hashable {
    case session(Session.ID)
    case tool(Tool)
}

private struct ToolOfApp: Equatable {
    let app: Session.ID
    let tool: Tool
}

struct SidebarView: View {
    @Environment(Workspace.self) private var workspace
    /// The app's own row is highlighted, not one of its tools: it was clicked or reached with
    /// the arrow keys. Picking a tool, in the list or with ⌘1–⌘7, highlights the tool again.
    @State private var highlightsApp = false

    var body: some View {
        List(selection: selection) {
            if !workspace.liveSessions.isEmpty {
                Section("Connected") { sessionRows(workspace.liveSessions) }
            }
            if !workspace.uninspectedApps.isEmpty {
                // Running in a Simulator but out of Lantern's sight: one click to look inside.
                Section("In Simulator") {
                    ForEach(workspace.uninspectedApps) { UninspectedRow(item: $0) }
                }
            }
            if !workspace.incompatibleApps.isEmpty {
                Section("Needs Update") {
                    ForEach(Array(workspace.incompatibleApps.values), id: \.self) { IncompatibleRow(incompatibility: $0) }
                }
            }
            if !workspace.recentSessions.isEmpty {
                Section("Recent") { sessionRows(workspace.recentSessions) }
            }
        }
        .listStyle(.sidebar)
        .onChange(of: workspace.selectedSession.map { ToolOfApp(app: $0.id, tool: $0.tool) }) { old, new in
            // ⌘1–⌘7 changed the tool of the same app: the tool takes the highlight back.
            if old?.app == new?.app { highlightsApp = false }
        }
        .contextMenu(forSelectionType: SidebarItem.self) { items in
            // App rows only: on a tool row, "Remove" would read as clearing that tool and take
            // the whole app away instead.
            let ids = Set(items.compactMap { item -> Session.ID? in
                if case .session(let id) = item { id } else { nil }
            })
            if ids.count == 1, let session = workspace.sessions.first(where: { ids.contains($0.id) }),
               let udid = session.info?.simulatorUDID, SimulatorLauncher.libraryURL != nil {
                Button("Relaunch with Lantern") {
                    Task { try? await workspace.relaunchWithLantern(session.bundleID, on: udid) }
                }
                Divider()
            }
            if !ids.isEmpty {
                Button("Remove", role: .destructive) { workspace.remove(ids) }
            }
        }
        .overlay {
            if workspace.sessions.isEmpty && workspace.incompatibleApps.isEmpty && workspace.uninspectedApps.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(Color.lantern)
                        .symbolEffect(.variableColor.iterative.reversing, options: .repeating)
                    Text("No apps yet")
                        .font(.headline)
                    Text("Run an app with Lantern in a Simulator\nor on a device connected by cable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Inspect Simulator App…") { workspace.isShowingSimulatorApps = true }
                        .controlSize(.small)
                        .padding(.top, 4)
                }
                .padding()
            }
        }
        .safeAreaInset(edge: .bottom) {
            DiscoveryFooter()
        }
    }

    /// Each app, with the selected one's tools right under it: they read as that app's, and
    /// the list stays short however many apps are connected.
    private func sessionRows(_ sessions: [Session]) -> some View {
        ForEach(sessions) { session in
            let isSelected = session.id == workspace.selection
            SessionRow(session: session, showsFailures: !isSelected)
                .tag(SidebarItem.session(session.id))
                .accessibilityIdentifier("sidebar.app.\(session.bundleID)")
            if isSelected {
                ForEach(Tool.allCases) { tool in
                    ToolRow(tool: tool, session: session)
                        .tag(SidebarItem.tool(tool))
                        .accessibilityIdentifier("sidebar.tool.\(tool.rawValue)")
                }
            }
        }
    }

    /// Picking an app opens the tool it was last on, picking a tool switches the selected app
    /// to it. Either row can hold the highlight, so the arrow keys move through apps and tools.
    private var selection: Binding<SidebarItem?> {
        Binding {
            guard let session = workspace.selectedSession else { return nil }
            return highlightsApp ? .session(session.id) : .tool(session.tool)
        } set: { item in
            switch item {
            case .session(let id):
                workspace.selection = id
                highlightsApp = true
            case .tool(let tool):
                workspace.selectedSession?.tool = tool
                highlightsApp = false
            // Clicking empty space would clear the selection; keep the app open instead.
            case nil: break
            }
        }
    }
}

/// One tool of the selected app, with what's worth a glance: failures in red, else a count.
private struct ToolRow: View {
    let tool: Tool
    let session: Session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Read once: both scan the session's stores, and the body uses each more than once.
        let failures = failures
        let count = count
        HStack(spacing: 6) {
            Label(tool.title, systemImage: tool.systemImage)
            Spacer(minLength: 4)
            if failures > 0 {
                FailedCountBadge(count: failures)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else if let count, count > 0 {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: Double(count)))
            }
        }
        // Counts roll and the failure badge pops in, briefly: a change you can see happen
        // without it pulling the eye from the tool in use. Nothing moves with Reduce Motion.
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: count)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.3), value: failures)
        .padding(.leading, 14)
        // The row reads as one element; its number is its value ("Network, 2 failed requests").
        .accessibilityElement(children: .combine)
        .accessibilityValue(failures > 0 ? "\(failures) failed requests" : count.map { "\($0)" } ?? "")
        // Dimmed, not restyled: the sidebar tints icons with the accent colour and turns them
        // white on the selected row, which an explicit foreground style would undo.
        .opacity(session.supports(tool) ? 1 : 0.5)
    }

    private var failures: Int { tool == .network ? session.network.failedCount : 0 }

    private var count: Int? {
        switch tool {
        case .network: session.network.transactions.count
        case .logs: session.logs.entries.count
        case .defaults: session.defaults.entries.count
        case .database: session.databases.files.count
        case .overview, .files, .push: nil
        }
    }
}

private struct FailedCountBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.caption2.weight(.bold).monospacedDigit())
            .contentTransition(.numericText(value: Double(count)))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.red.opacity(0.85), in: Capsule())
            .help("Failed requests")
    }
}

private struct SessionRow: View {
    let session: Session
    /// Off for the selected app, whose Network row shows them instead.
    var showsFailures = true

    var body: some View {
        HStack(spacing: 10) {
            AppIconView(session: session, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(session.appName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if session.isDemo {
                        Badge(text: "DEMO", color: .lantern)
                    } else if session.info?.isInjected == true {
                        Badge(text: "NO SDK", color: .teal)
                            .help("Lantern was inserted at launch; the app itself has no SDK.")
                    }
                }
                HStack(spacing: 4) {
                    if let route = session.route {
                        Image(systemName: route.symbol).help(route.title)
                    }
                    Text([session.deviceName, session.systemDescription].filter { !$0.isEmpty }.joined(separator: " · "))
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if showsFailures, session.network.failedCount > 0 {
                FailedCountBadge(count: session.network.failedCount)
            }
            StatusDot(status: session.status)
        }
        .padding(.vertical, 4)
    }
}

/// An app running in a Simulator without Lantern inside, with the button that puts it there.
private struct UninspectedRow: View {
    @Environment(Workspace.self) private var workspace
    let item: Workspace.UninspectedApp
    @State private var icon: NSImage?
    @State private var isLaunching = false
    @State private var error: String?

    var body: some View {
        HStack(spacing: 10) {
            SimulatorAppIcon(app: item.app, image: icon, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.app.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                // The Inspect button beside it says the rest; the device tells two Simulators apart.
                Text(error ?? item.device.name)
                    .font(.caption)
                    .foregroundStyle(error == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    .lineLimit(1)
                    .help(error ?? "Running without Lantern: no SDK inside")
            }
            Spacer(minLength: 4)
            if isLaunching {
                ProgressView().controlSize(.small)
            } else {
                Button("Inspect", action: inspect)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Relaunch \(item.app.name) with Lantern inside: no SDK, no code changes")
            }
        }
        .padding(.vertical, 4)
        .task(id: item.app.bundlePath) {
            let app = item.app
            icon = await Task.detached { SimulatorLauncher.icon(for: app) }.value
        }
    }

    /// The spinner stays until the app connects and its row goes away: back as a button any
    /// sooner, a second click would relaunch the app it's waiting for. If it doesn't connect
    /// within the 20 s a relaunch is given, the button comes back.
    private func inspect() {
        isLaunching = true
        error = nil
        Task {
            do {
                try await workspace.relaunchWithLantern(item.app.bundleID, on: item.device.udid)
                try? await Task.sleep(for: .seconds(20))
            } catch {
                self.error = error.localizedDescription
            }
            isLaunching = false
        }
    }
}

/// An app we found but can't talk to: says which side to update.
private struct IncompatibleRow: View {
    let incompatibility: Incompatibility

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
                .frame(width: 34, height: 34)
                .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 34 * 0.225, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(incompatibility.appName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text("Protocol v\(incompatibility.appProtocolVersion) · this app speaks v\(incompatibility.hostProtocolVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .help(incompatibility.advice)
    }
}

private struct DiscoveryFooter: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(Color.lantern)
                    .symbolEffect(.pulse, options: .repeating)
                Text(sourcesText)
                    .lineLimit(1)
                Spacer()
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        // Before macOS 26 the sidebar's rows would show through under it once the list scrolls;
        // the glass sidebar of macOS 26 needs nothing.
        .background {
            if #unavailable(macOS 26) { Rectangle().fill(.bar) }
        }
    }

    private var sourcesText: String {
        let usb = workspace.usbDeviceCount
        let devices = usb == 0 ? "no USB devices" : usb == 1 ? "1 USB device" : "\(usb) USB devices"
        let tests = workspace.testRunRoutes.count
        return "Simulator · \(devices)" + (tests == 0 ? "" : " · \(tests) test run\(tests == 1 ? "" : "s") hidden")
    }
}
