//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternHost
import SwiftUI

/// Lists the apps installed on booted Simulators and relaunches one with Lantern inserted:
/// no SDK, no code changes.
struct SimulatorAppsView: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    @State private var devices: [SimulatorDevice] = []
    @State private var deviceID: SimulatorDevice.ID?
    @State private var apps: [SimulatorApp] = []
    @State private var icons: [SimulatorApp.ID: NSImage] = [:]
    @State private var isLoading = true
    @State private var launching: SimulatorApp.ID?
    @State private var error: String?
    @State private var isShowingXcodeSetup = false
    @State private var query = ""
    @AppStorage(SimulatorLauncher.interceptsAllSessionsKey) private var interceptsAllSessions = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(20)
            if apps.count > 6 {
                TextField("Filter apps", text: $query, prompt: Text("Filter by name or bundle ID"))
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
            }
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: 560, height: 520)
        .task { await reload() }
        .task(id: deviceID) { await loadApps() }
        // The field only shows for longer lists: a filter left from another Simulator, or from
        // before a refresh shortened the list, would hide apps with no field left to clear it.
        .onChange(of: deviceID) {
            query = ""
            apps = []
            error = nil
        }
        .onChange(of: apps.count) { if apps.count <= 6 { query = "" } }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "iphone.badge.play")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.lantern)
                .frame(width: 40, height: 40)
                .background(Color.lantern.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text("Inspect a Simulator App").font(.title2.weight(.semibold))
                Text("Relaunches the app with Lantern inside. No SDK, no code changes.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if devices.count > 1 {
                Picker("Simulator", selection: $deviceID) {
                    ForEach(devices) { device in
                        Text("\(device.name) · \(device.system)").tag(Optional(device.id))
                    }
                }
                .labelsHidden()
                .fixedSize()
            } else if let device = devices.first {
                Text("\(device.name) · \(device.system)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && (devices.isEmpty || apps.isEmpty) {
            ProgressView()
        } else if devices.isEmpty {
            ContentUnavailableView {
                Label("No Simulator Running", systemImage: "iphone.slash")
            } description: {
                Text("Boot an iOS Simulator, then refresh.")
            } actions: {
                Button("Open Simulator") { SimulatorLauncher.openSimulatorApp() }
                Button("Refresh") { Task { await reload() } }
            }
        } else if apps.isEmpty {
            ContentUnavailableView(
                "No Apps Installed",
                systemImage: "square.dashed",
                description: Text("Run an app on this Simulator from Xcode once, then come back.")
            )
        } else {
            List(shownApps) { app in
                row(app)
            }
            .listStyle(.inset)
            .overlay {
                if shownApps.isEmpty { ContentUnavailableView.search(text: query) }
            }
        }
    }

    private func row(_ app: SimulatorApp) -> some View {
        HStack(spacing: 12) {
            icon(for: app)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(app.bundleID).font(.code(.caption)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let session = liveSession(for: app) {
                Badge(text: session.info?.isInjected == true ? "INSPECTING" : "SDK CONNECTED", color: .green)
            }
            if launching == app.id {
                ProgressView().controlSize(.small).frame(width: 150)
            } else {
                Button("Relaunch with Lantern") { relaunch(app) }
                    .controlSize(.small)
                    .disabled(launching != nil)
                    .frame(width: 150, alignment: .trailing)
            }
        }
        .padding(.vertical, 3)
    }

    private func icon(for app: SimulatorApp) -> some View {
        SimulatorAppIcon(app: app, image: icons[app.id])
    }

    /// The note on its own line, the controls under it: side by side in the popover's width,
    /// the note wrapped to five lines.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .lineLimit(3)
                    .textSelection(.enabled)
            } else {
                Text("Running from Xcode? Add Lantern to the scheme instead and keep the debugger. Apps that embed the SDK use their own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Toggle("All sessions", isOn: $interceptsAllSessions)
                    .toggleStyle(.checkbox)
                    .fixedSize()
                    .help("""
                        Record and mock every URLSession the app creates (its own, Alamofire, Moya), not only \
                        URLSession.shared. Certificate pinning done in a session delegate is bypassed while on.
                        """)
                Spacer()
                Button("Use from Xcode…") { isShowingXcodeSetup = true }
                    .disabled(SimulatorLauncher.libraryURL == nil)
                    .popover(isPresented: $isShowingXcodeSetup, arrowEdge: .top) {
                        XcodeSchemeSetup(libraryPath: SimulatorLauncher.installedLibraryURL.path)
                    }
                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh")
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private var shownApps: [SimulatorApp] {
        apps.filter { SimulatorProcesses.app(named: $0.name, bundleID: $0.bundleID, matches: query) }
    }

    // MARK: - Actions

    private func liveSession(for app: SimulatorApp) -> Session? {
        guard let deviceID else { return nil }
        return workspace.liveSessions.first {
            SimulatorProcesses.session(bundleID: $0.bundleID, isSimulator: $0.info?.isSimulator == true,
                                       simulatorUDID: $0.info?.simulatorUDID, isApp: app.bundleID, on: deviceID)
        }
    }

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            devices = try await SimulatorLauncher.bootedDevices()
            error = nil
        } catch {
            devices = []
            self.error = error.localizedDescription
        }
        if deviceID == nil || !devices.contains(where: { $0.id == deviceID }) {
            deviceID = devices.first?.id
        } else {
            await loadApps()
        }
    }

    private func loadApps() async {
        guard let deviceID else {
            apps = []
            return
        }
        isLoading = true
        // Another Simulator picked meanwhile is still loading.
        defer { if deviceID == self.deviceID { isLoading = false } }
        do {
            let installed = try await SimulatorLauncher.installedApps(on: deviceID)
            guard deviceID == self.deviceID else { return } // another Simulator was picked meanwhile
            apps = installed
        } catch {
            guard deviceID == self.deviceID else { return }
            apps = []
            self.error = error.localizedDescription
        }
        let current = apps
        let loaded = await Task.detached {
            current.reduce(into: [SimulatorApp.ID: NSImage]()) { $0[$1.id] = SimulatorLauncher.icon(for: $1) }
        }.value
        icons = loaded
    }

    private func relaunch(_ app: SimulatorApp) {
        guard let deviceID else { return }
        launching = app.id
        error = nil
        Task {
            defer { launching = nil }
            do {
                try await workspace.relaunchWithLantern(app.bundleID, on: deviceID)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Inserting the library from the scheme: every Run from Xcode then has Lantern inside, and
/// the debugger stays attached (Xcode appends its own libraries to this variable).
private struct XcodeSchemeSetup: View {
    let libraryPath: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Use from Xcode").font(.headline)
            Text("Product › Scheme › Edit Scheme… › Run › Arguments › Environment Variables, then add:")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            field("Name", "DYLD_INSERT_LIBRARIES")
            field("Value", libraryPath)
            Text("""
                Lantern reaches every URLSession the app creates, so mocks work for Alamofire and Moya too. \
                To keep certificate pinning, also add LANTERN_INTERCEPT_ALL_SESSIONS = 0.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("""
                Every Run in a Simulator then has Lantern inside, with the debugger attached. \
                The path is specific to this Mac (Lantern keeps the library up to date there), so keep it \
                out of shared schemes, or untick it there. If the file is missing, the app just runs without it.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 460)
    }

    private func field(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
                .padding(.top, 2)
            Text(value)
                .font(.code(size: 11.5))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            CopyButton(text: { value })
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(8)
        .background(Color.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// A Simulator app's home-screen icon, or its initial on a colour of its own.
struct SimulatorAppIcon: View {
    let app: SimulatorApp
    let image: NSImage?
    var size: CGFloat = 32

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                let tint = Palette.color(for: app.bundleID)
                ZStack {
                    LinearGradient(colors: [tint.opacity(0.85), tint], startPoint: .top, endPoint: .bottom)
                    Text(String(app.name.prefix(1)).uppercased())
                        .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
    }
}
