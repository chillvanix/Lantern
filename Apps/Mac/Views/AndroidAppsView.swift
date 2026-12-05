//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternHost
import SwiftUI

/// Lists the apps on an Android device or emulator and starts Lantern's agent in one: no SDK,
/// no code changes (docs/android-no-sdk.md). The Android twin of ``SimulatorAppsView``.
///
/// Apps that aren't debuggable are listed too, below the others and without buttons, so a
/// missing app is explained rather than hidden: the agent can't run in them.
struct AndroidAppsView: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    @State private var devices: [AndroidDeviceApps] = []
    @State private var serial: AndroidDeviceApps.ID?
    @State private var isLoading = true
    @State private var starting: AndroidInstalledApp.ID?
    @State private var error: String?

    private var device: AndroidDeviceApps? { devices.first { $0.id == serial } }

    /// Debuggable apps first, as they are the ones that can be inspected.
    private var apps: [AndroidInstalledApp] {
        let apps = device?.apps ?? []
        return apps.filter(\.isDebuggable) + apps.filter { !$0.isDebuggable }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(20)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: 640, height: 540)
        .task { await reload() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            AndroidHead()
                .fill(Color.lantern, style: FillStyle(eoFill: true))
                .frame(width: 24, height: 16)
                .frame(width: 40, height: 40)
                .background(Color.lantern.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text("Inspect an Android App").font(.title2.weight(.semibold))
                Text("Starts a debuggable app with Lantern's agent inside. No SDK, no code changes.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if devices.count > 1 {
                Picker("Device", selection: $serial) {
                    ForEach(devices) { device in
                        Text(device.title).tag(Optional(device.id))
                    }
                }
                .labelsHidden()
                .fixedSize()
            } else if let device = devices.first {
                Text(device.title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && devices.isEmpty {
            ProgressView()
        } else if devices.isEmpty {
            ContentUnavailableView {
                Label("No Android Device", systemImage: "candybarphone")
            } description: {
                Text("Start an emulator, or connect a device with USB debugging on, then refresh.")
            } actions: {
                Button("Refresh") { Task { await reload() } }
            }
        } else if apps.isEmpty {
            ContentUnavailableView(
                "No Apps Installed",
                systemImage: "square.dashed",
                description: Text("Install a debug build on this device (Run in Android Studio, or ./gradlew installDebug), then refresh.")
            )
        } else {
            List(apps) { app in
                row(app)
            }
            .listStyle(.inset)
        }
    }

    private func row(_ app: AndroidInstalledApp) -> some View {
        HStack(spacing: 12) {
            icon(for: app)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.packageName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(app.isRunning ? "Running" : "Not running").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if liveSession(for: app) != nil {
                Badge(text: "CONNECTED", color: .green)
            }
            if !app.isDebuggable {
                Badge(text: "NOT DEBUGGABLE", color: .secondary)
                    .help("Lantern's agent runs only in debuggable builds, such as a debug build type. Install one, or add the Lantern SDK.")
            } else if starting == app.id {
                ProgressView().controlSize(.small).frame(width: 220)
            } else {
                HStack(spacing: 6) {
                    Button("Attach") { start(app, attaching: true) }
                        .disabled(!app.isRunning || starting != nil)
                        .help("Starts Lantern in the running app without restarting it. OkHttp clients it built earlier aren't recorded.")
                    Button("Relaunch with Lantern") { start(app, attaching: false) }
                        .disabled(starting != nil)
                        .help("Restarts the app with Lantern inside, so every request is recorded. Unsaved state in the app is lost.")
                }
                .controlSize(.small)
                .frame(width: 220, alignment: .trailing)
            }
        }
        .padding(.vertical, 3)
        .opacity(app.isDebuggable ? 1 : 0.6)
    }

    /// Android apps keep their icons in compiled resources, which only aapt can read; a
    /// monogram of the package name's last part ("nosdk" for dev.lantern.demo.nosdk) stands in.
    private func icon(for app: AndroidInstalledApp) -> some View {
        let name = app.packageName.split(separator: ".").last.map(String.init) ?? app.packageName
        return MonogramTile(name: name, seed: app.packageName)
            .frame(width: 32, height: 32)
            .clipShape(RoundedRectangle(cornerRadius: 32 * 0.225, style: .continuous))
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .lineLimit(4)
                    .textSelection(.enabled)
            } else {
                Text("""
                    Android 10 or newer. Records OkHttp (and Retrofit, Ktor, Coil on it), Logcat, preferences, files \
                    and pushes. Apps with the SDK use their own.
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button {
                Task { await reload() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh")
            .disabled(isLoading)
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - Actions

    private func liveSession(for app: AndroidInstalledApp) -> Session? {
        guard let serial else { return nil }
        return workspace.liveSessions.first { $0.bundleID == app.packageName && $0.runs(on: .android(serial: serial)) }
    }

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            devices = try await AndroidAgent.devices()
            error = nil
        } catch {
            devices = []
            self.error = error.localizedDescription
        }
        if serial == nil || !devices.contains(where: { $0.id == serial }) {
            serial = devices.first?.id
        }
    }

    private func start(_ app: AndroidInstalledApp, attaching: Bool) {
        guard let serial else { return }
        starting = app.id
        error = nil
        Task {
            defer { starting = nil }
            do {
                try await workspace.startLantern(inAndroidApp: app.packageName, on: serial, attaching: attaching)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
