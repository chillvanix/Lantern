//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

// What adb prints, read into values. Kept apart from running adb so every format can be
// tested with captured text, and so a change in adb's output touches one parser.

/// A device or emulator as `adb devices -l` lists it.
public struct ADBDevice: Hashable, Sendable {
    /// adb's word for the device's state. Only ``online`` devices run commands.
    public enum State: Hashable, Sendable {
        case online
        case offline
        /// Waiting for the user to allow USB debugging on the device.
        case unauthorized
        case authorizing
        case connecting
        /// The Mac's user can't open the USB device (rare on macOS, common on Linux).
        case noPermissions
        case other(String)

        init(word: String) {
            switch word {
            case "device": self = .online
            case "offline": self = .offline
            case "unauthorized": self = .unauthorized
            case "authorizing": self = .authorizing
            case "connecting": self = .connecting
            case "no": self = .noPermissions // "no permissions (…)"
            default: self = .other(word)
            }
        }
    }

    public let serial: String
    public let state: State
    /// `model:` from the long listing, with adb's underscores turned back into spaces.
    public let model: String?

    public init(serial: String, state: State, model: String? = nil) {
        self.serial = serial
        self.state = state
        self.model = model
    }

    public var isEmulator: Bool { Self.isEmulator(serial: serial) }

    /// Emulators are named after the console port they listen on: `emulator-5554`.
    public static func isEmulator(serial: String) -> Bool { serial.hasPrefix("emulator-") }

    /// What to call the device in the window.
    public var displayName: String { model ?? serial }

    /// Parses `adb devices -l`:
    ///
    /// ```
    /// List of devices attached
    /// emulator-5554          device product:sdk_gphone64_arm64 model:sdk_gphone64_arm64 device:emu64a transport_id:1
    /// 0A1B2C3D4E5F           unauthorized usb:1-1 transport_id:2
    /// ```
    ///
    /// Lines adb adds while it starts its server (`* daemon started successfully`) and the
    /// header are skipped.
    public static func parseList(_ text: String) -> [ADBDevice] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 2, !line.hasPrefix("*"), !line.hasPrefix("List of devices") else { return nil }
            let model = fields.dropFirst(2)
                .first { $0.hasPrefix("model:") }
                .map { $0.dropFirst("model:".count).replacingOccurrences(of: "_", with: " ") }
            return ADBDevice(serial: fields[0], state: State(word: fields[1]), model: model)
        }
    }
}

/// A Lantern app's listening socket on an Android device: `@lantern_<package>_<pid>` in
/// the abstract namespace (docs/protocol.md §2.3).
public struct AndroidAppSocket: Hashable, Sendable {
    public static let namePrefix = "lantern_"

    /// The abstract name, without the `@` the kernel prints in front of it.
    public let name: String
    /// What the name says the package is. Only a hint: the app's hello is what counts, and
    /// the SDK shortens long package names to fit the 107 bytes a name may hold.
    public let packageName: String
    public let pid: Int

    public init(name: String, packageName: String, pid: Int) {
        self.name = name
        self.packageName = packageName
        self.pid = pid
    }

    /// Reads the socket name back; `nil` for anything that isn't a Lantern socket.
    public init?(name: String) {
        guard name.hasPrefix(Self.namePrefix) else { return nil }
        let identity = name.dropFirst(Self.namePrefix.count)
        // Package names may contain `_`; the pid is what follows the last one.
        guard let separator = identity.lastIndex(of: "_"), separator > identity.startIndex,
              let pid = Int(identity[identity.index(after: separator)...]), pid > 0 else { return nil }
        self.init(name: name, packageName: String(identity[..<separator]), pid: pid)
    }

    /// Every listening Lantern socket in `/proc/net/unix`:
    ///
    /// ```
    /// Num       RefCount Protocol Flags    Type St Inode Path
    /// 0000000000000000: 00000002 00000000 00010000 0001 01 34090 @lantern_coffee.brew_5863
    /// ```
    ///
    /// Flags `00010000` (`__SO_ACCEPTCON`) and state `01` (unconnected) mark a listening
    /// socket; the connections an app has accepted on the same name are left out. A name can
    /// be listed once per network namespace, so duplicates are dropped.
    public static func parseTable(_ text: String) -> [AndroidAppSocket] {
        var seen: Set<AndroidAppSocket> = []
        return text.split(whereSeparator: \.isNewline).dropFirst().compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 8, fields[3] == "00010000", fields[5] == "01", fields[7].hasPrefix("@"),
                  let socket = AndroidAppSocket(name: String(fields[7].dropFirst())),
                  seen.insert(socket).inserted else { return nil }
            return socket
        }
    }
}

/// One line of `adb forward --list`: a TCP port on this Mac forwarded to a device.
public struct ADBForward: Hashable, Sendable {
    public let serial: String
    public let localPort: UInt16
    /// Where it leads on the device, e.g. `localabstract:lantern_coffee.brew_5863`.
    public let remote: String

    public init(serial: String, localPort: UInt16, remote: String) {
        self.serial = serial
        self.localPort = localPort
        self.remote = remote
    }

    /// The Lantern socket this forward leads to, if it leads to one.
    public var lanternSocketName: String? {
        let prefix = "localabstract:"
        guard remote.hasPrefix(prefix) else { return nil }
        let name = String(remote.dropFirst(prefix.count))
        return AndroidAppSocket(name: name) == nil ? nil : name
    }

    /// Parses `adb forward --list`: `emulator-5554 tcp:54321 localabstract:lantern_coffee.brew_5863`.
    /// Forwards from anything but a TCP port (adb allows Unix sockets too) are skipped.
    public static func parseList(_ text: String) -> [ADBForward] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count == 3, fields[1].hasPrefix("tcp:"), let port = UInt16(fields[1].dropFirst("tcp:".count)) else { return nil }
            return ADBForward(serial: fields[0], localPort: port, remote: fields[2])
        }
    }
}
