//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost

/// An Android device or emulator adb reaches, with the apps the user installed on it.
nonisolated struct AndroidDeviceApps: Identifiable, Hashable, Sendable {
    let device: ADBDevice
    /// `nil` when the device didn't say (it went away while being asked).
    let version: AndroidVersion?
    let apps: [AndroidInstalledApp]

    var id: String { device.serial }
    var serial: String { device.serial }
    /// "Pixel 9 · Android 16 (API 36)"
    var title: String { [device.displayName, version?.displayName].compactMap(\.self).joined(separator: " · ") }
}

/// "Inspect an Android App…": the Mac app's side of Lantern's agent for Android apps built
/// without the SDK (docs/android-no-sdk.md), as ``SimulatorLauncher`` is for Simulator apps.
///
/// The Mac app carries `lantern-agent.apk` in its resources (Scripts/build-android-agent.sh,
/// Apps/project.yml) and unpacks it into Application Support, one folder per version, the
/// first time an app is started with it. The device gets its own copy at every start, in
/// the app's `code_cache`, so nothing on the Mac needs to stay in step with a device.
nonisolated enum AndroidAgent {
    /// `~/Library/Application Support/Lantern/AndroidAgent/<version>/`
    static let installDirectory = URL.applicationSupportDirectory.appending(path: "Lantern/AndroidAgent")

    /// Whether this build of Lantern carries the agent: Debug builds made without a JDK or the
    /// Android SDK don't.
    static var bundledArchive: URL? {
        Bundle.main.url(forResource: "lantern-agent", withExtension: "apk")
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }

        static let notBundled = Failure(message: """
            This build of Lantern doesn't include the Android agent. Build Lantern with a JDK and the \
            Android SDK installed (Scripts/build-android-agent.sh).
            """)
        static let adbMissing = Failure(message: AndroidSource.adbMissing)
    }

    /// The online devices and emulators, each with its apps. A device that fails to answer is
    /// listed with no apps rather than failing the whole list.
    static func devices() async throws -> [AndroidDeviceApps] {
        let adb = try locateADB()
        let online = try await adb.devices().filter { $0.state == .online }
        var listed: [AndroidDeviceApps] = []
        for device in online {
            let version = try? await adb.androidVersion(on: device.serial)
            let apps = (try? await adb.installedApps(on: device.serial)) ?? []
            listed.append(AndroidDeviceApps(device: device, version: version, apps: apps))
        }
        return listed
    }

    /// A launcher for the adb Settings name, with the agent this build carries unpacked.
    static func launcher() async throws -> AndroidAgentLauncher {
        let adb = try locateADB()
        guard let archive = bundledArchive else { throw Failure.notBundled }
        let bundle = try await AndroidAgentBundle.unpack(archive, into: installDirectory)
        return AndroidAgentLauncher(adb: adb, bundle: bundle)
    }

    private static func locateADB() throws -> ADB {
        guard let executable = AndroidSettings.adbLocator.locate() else { throw Failure.adbMissing }
        return ADB(executable: executable)
    }
}
