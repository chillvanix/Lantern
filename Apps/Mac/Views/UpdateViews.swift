//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import SwiftUI

/// A newer Lantern, at the foot of the sidebar: out of the way of the tools, yet seen.
struct UpdateBanner: View {
    @Environment(Updater.self) private var updater

    var body: some View {
        if let release = updater.available {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(Color.lantern)
                SwiftUI.Link("Lantern \(release.version) is out", destination: release.page)
                    .foregroundStyle(.primary)
                    .help("Open the release notes")
                    .lineLimit(1)
                Spacer(minLength: 4)
                if updater.homebrew != nil {
                    Button(updater.isUpdating ? "Updating…" : "Update") { updater.updateAndRelaunch() }
                        .disabled(updater.isUpdating)
                        .help("Quit Lantern, update it with Homebrew and open it again")
                } else {
                    SwiftUI.Link("Download", destination: release.page)
                }
                Button {
                    updater.dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Not now: the next release shows here again")
                .accessibilityLabel("Dismiss")
            }
            .controlSize(.small)
            .font(.caption)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("sidebar.update")
        }
    }
}

extension View {
    /// The menu's "Check for Updates…" answer, and a failed update reported on the next launch.
    func updateAlerts(_ updater: Updater) -> some View {
        modifier(UpdateAlerts(updater: updater))
    }
}

private struct UpdateAlerts: ViewModifier {
    @Bindable var updater: Updater

    func body(content: Content) -> some View {
        content
            .alert(
                updater.manualCheckResult ?? "",
                isPresented: Binding { updater.manualCheckResult != nil } set: { if !$0 { updater.manualCheckResult = nil } }
            ) {
                if updater.available != nil, updater.homebrew != nil {
                    Button("Update and Relaunch") { updater.updateAndRelaunch() }
                    Button("Later", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            }
            .alert(
                "Lantern wasn't updated",
                isPresented: Binding { updater.failureLog != nil } set: { if !$0 { updater.failureLog = nil } },
                presenting: updater.failureLog
            ) { log in
                Button("Show Log") { NSWorkspace.shared.open(log) }
                Button("Copy Command") { Pasteboard.copy(Updater.manualCommand) }
                Button("OK", role: .cancel) {}
            } message: { _ in
                Text("Homebrew couldn't finish the update, so this is the version you had. "
                    + "The log says why; to try again in Terminal, run \(Updater.manualCommand).")
            }
    }
}
