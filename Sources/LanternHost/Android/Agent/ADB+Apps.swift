//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// What a host asks a device before offering to start Lantern in one of its apps.
extension ADB {
    /// The Android release the device runs.
    public func androidVersion(on serial: String) async throws -> AndroidVersion {
        let printed = try await shell(AndroidVersion.command, on: serial)
        guard let version = AndroidVersion.parse(printed) else {
            throw Failure.unexpectedOutput(command: "shell \(AndroidVersion.command)", output: printed)
        }
        return version
    }

    /// The apps the user installed on the device, debuggable or not, sorted by package name.
    /// The ones that aren't debuggable are listed too, so a host can say why Lantern can't
    /// run in them instead of leaving them out without a word.
    public func installedApps(on serial: String) async throws -> [AndroidInstalledApp] {
        // A `run-as` per app: a few seconds on a phone with a hundred apps.
        AndroidInstalledApp.parseListing(try await shell(AndroidInstalledApp.listingCommand, on: serial, timeout: .seconds(60)))
    }
}
