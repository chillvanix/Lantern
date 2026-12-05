//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost

/// The Android part of Settings, kept in the app's user defaults.
///
/// Nonisolated: discovery reads it from its own task at every scan. `UserDefaults` is safe
/// to read from any thread.
nonisolated enum AndroidSettings {
    /// The adb the user chose; empty or missing means "look in the usual places".
    static let adbPathKey = "android.adbPath"

    static var adbLocator: ADBLocator {
        ADBLocator(customPath: UserDefaults.standard.string(forKey: adbPathKey))
    }
}
