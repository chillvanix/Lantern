//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternKit
import SwiftUI

struct SidebarView: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        @Bindable var workspace = workspace
        List(selection: $workspace.selection) {
            if !workspace.liveSessions.isEmpty {
                Section("Connected") {
                    ForEach(workspace.liveSessions) { SessionRow(session: $0).tag($0.id) }
                }
            }
            if !workspace.incompatibleApps.isEmpty {
                Section("Needs Update") {
                    ForEach(Array(workspace.incompatibleApps.values), id: \.self) { IncompatibleRow(incompatibility: $0) }
                }
            }
            if !workspace.recentSessions.isEmpty {
                Section("Recent") {
                    ForEach(workspace.recentSessions) { SessionRow(session: $0).tag($0.id) }
                }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: Session.ID.self) { ids in
            if ids.count == 1, let session = workspace.sessions.first(where: { ids.contains($0.id) }),
               let udid = session.info?.simulatorUDID, SimulatorLauncher.libraryURL != nil {
                Button("Relaunch with Lantern") {
                    Task { try? await workspace.relaunchWithLantern(session.bundleID, on: udid) }
                }
                Divider()
            }
            Button("Remove", role: .destructive) { workspace.remove(ids) }
                .disabled(ids.isEmpty)
        }
        .overlay {
            if workspace.sessions.isEmpty && workspace.incompatibleApps.isEmpty {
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
}

private struct SessionRow: View {
    let session: Session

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
            if session.network.failedCount > 0 {
                Text("\(session.network.failedCount)")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.red.opacity(0.85), in: Capsule())
                    .help("Failed requests")
            }
            StatusDot(status: session.status)
        }
        .padding(.vertical, 4)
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
                Button {
                    workspace.isShowingSimulatorApps = true
                } label: {
                    Image(systemName: "iphone.badge.play")
                }
                .buttonStyle(.borderless)
                .help("Inspect a Simulator app without the SDK (⇧⌘L)")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private var sourcesText: String {
        let usb = workspace.usbDeviceCount
        let devices = usb == 0 ? "no USB devices" : usb == 1 ? "1 USB device" : "\(usb) USB devices"
        let tests = workspace.testRunRoutes.count
        return "Simulator · \(devices)" + (tests == 0 ? "" : " · \(tests) test run\(tests == 1 ? "" : "s") hidden")
    }
}
