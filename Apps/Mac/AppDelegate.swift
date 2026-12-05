//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit

/// Lets the workspace tidy up before the app quits: adb forwards outlive the process that
/// made them, so they are removed first. Quitting never waits longer than a moment for it.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var workspace: Workspace?

    private static let cleanupLimit: Duration = .seconds(2)
    private var isTerminating = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let workspace, !isTerminating else { return .terminateNow }
        isTerminating = true
        Task {
            await workspace.stop()
            reply(sender)
        }
        Task {
            // A hung adb mustn't keep Lantern from quitting.
            try? await Task.sleep(for: Self.cleanupLimit)
            reply(sender)
        }
        return .terminateLater
    }

    /// Answers the pending termination once, whichever task gets here first.
    private func reply(_ application: NSApplication) {
        guard workspace != nil else { return }
        workspace = nil
        application.reply(toApplicationShouldTerminate: true)
    }
}
