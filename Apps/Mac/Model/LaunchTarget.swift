//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost

/// A device Lantern starts apps on itself, to recognise an app's session when it connects
/// afterwards: a Simulator ("Inspect a Simulator App…") or an Android device or emulator
/// ("Inspect an Android App…").
enum LaunchTarget: Hashable, Sendable {
    case simulator(udid: String)
    /// Named by its adb serial, e.g. `emulator-5554`.
    case android(serial: String)
}

extension Session {
    /// Whether the app runs on `target`. An iOS app says which Simulator in its hello; an
    /// Android app doesn't know its adb serial, so its route says which device it was found on.
    func runs(on target: LaunchTarget) -> Bool {
        switch target {
        case .simulator(let udid):
            return info?.simulatorUDID == udid
        case .android(let serial):
            guard case .adb(let routeSerial, _)? = route else { return false }
            return routeSerial == serial
        }
    }
}
