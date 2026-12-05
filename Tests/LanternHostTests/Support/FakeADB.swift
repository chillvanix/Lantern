//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import Synchronization

/// adb and the devices behind it, simulated: answers the commands ``ADB`` runs from a model
/// of devices, their listening Lantern sockets and adb's forwards, and records every command.
/// Tests change the model (an app quits, a device is unplugged) and watch what the host does.
final class FakeADB: CommandRunner {
    struct Device {
        var state = "device"
        var model: String?
        var sockets: [String] = []
        /// `adb shell` fails on it, as on a device that's busy rebooting.
        var shellFails = false
    }

    private struct State {
        var devices: [(serial: String, device: Device)] = []
        var forwards: [ADBForward] = []
        var nextPort: UInt16 = 50_001
        var commands: [[String]] = []
    }

    static let executable = URL(filePath: "/fake/platform-tools/adb")

    private let state = Mutex(State())

    var adb: ADB { ADB(executable: Self.executable, runner: self) }

    // MARK: - The model

    func attach(_ serial: String, _ device: Device = Device()) {
        state.withLock { state in
            state.devices.removeAll { $0.serial == serial }
            state.devices.append((serial, device))
        }
    }

    /// Unplugging takes the device's forwards with it, as in adb.
    func detach(_ serial: String) {
        state.withLock { state in
            state.devices.removeAll { $0.serial == serial }
            state.forwards.removeAll { $0.serial == serial }
        }
    }

    func update(_ serial: String, _ change: (inout Device) -> Void) {
        state.withLock { state in
            guard let index = state.devices.firstIndex(where: { $0.serial == serial }) else { return }
            change(&state.devices[index].device)
        }
    }

    /// A forward some other run or program made.
    func addForward(_ serial: String, port: UInt16, to socket: String) {
        state.withLock { $0.forwards.append(ADBForward(serial: serial, localPort: port, remote: "localabstract:\(socket)")) }
    }

    var forwards: [ADBForward] { state.withLock { $0.forwards } }
    var commands: [[String]] { state.withLock { $0.commands } }

    func clearCommands() {
        state.withLock { $0.commands = [] }
    }

    /// The commands that changed forwards, in order: `forward tcp:0 …` and `forward --remove …`.
    var forwardChanges: [[String]] {
        commands.filter { $0.contains("forward") && !$0.contains("--list") }
    }

    // MARK: - CommandRunner

    func run(_ executable: URL, arguments: [String], timeout: Duration) async throws -> CommandResult {
        state.withLock { state in
            state.commands.append(arguments)
            return Self.answer(arguments, in: &state)
        }
    }

    private static func answer(_ arguments: [String], in state: inout State) -> CommandResult {
        switch arguments {
        case ["devices", "-l"]:
            let lines = state.devices.map { serial, device in
                "\(serial)\t\(device.state)" + (device.model.map { " product:x model:\($0) device:y" } ?? "") + " transport_id:1"
            }
            return CommandResult(status: 0, output: (["List of devices attached"] + lines).joined(separator: "\n") + "\n\n")
        case ["forward", "--list"]:
            return CommandResult(status: 0, output: state.forwards.map { "\($0.serial) tcp:\($0.localPort) \($0.remote)\n" }.joined())
        default:
            break
        }
        guard arguments.count >= 3, arguments[0] == "-s" else { return CommandResult(status: 1, output: "", error: "unknown command") }
        let serial = arguments[1]
        guard let device = state.devices.first(where: { $0.serial == serial })?.device, device.state == "device" else {
            return CommandResult(status: 1, output: "", error: "adb: device '\(serial)' not found")
        }
        switch Array(arguments.dropFirst(2)) {
        case ["shell", "cat", "/proc/net/unix"]:
            if device.shellFails { return CommandResult(status: 1, output: "", error: "error: closed") }
            return CommandResult(status: 0, output: table(device.sockets))
        case let command where command.count == 3 && command[0] == "forward" && command[1] == "tcp:0":
            let port = state.nextPort
            state.nextPort += 1
            state.forwards.append(ADBForward(serial: serial, localPort: port, remote: command[2]))
            return CommandResult(status: 0, output: "\(port)\n")
        case let command where command.count == 3 && command[0] == "forward" && command[1] == "--remove":
            let port = UInt16(command[2].dropFirst("tcp:".count))
            guard state.forwards.contains(where: { $0.serial == serial && $0.localPort == port }) else {
                return CommandResult(status: 1, output: "", error: "adb: error: listener '\(command[2])' not found")
            }
            state.forwards.removeAll { $0.serial == serial && $0.localPort == port }
            return CommandResult(status: 0, output: "")
        default:
            return CommandResult(status: 1, output: "", error: "unknown command")
        }
    }

    /// `/proc/net/unix` with the device's Lantern sockets listening, plus the noise a real
    /// table has: an unnamed socket, a system socket, and an accepted connection on one name.
    static func table(_ sockets: [String]) -> String {
        var lines = [
            "Num       RefCount Protocol Flags    Type St Inode Path",
            "0000000000000000: 00000003 00000000 00000000 0005 03 11163 /dev/socket/adbd",
            "0000000000000000: 00000002 00000000 00000000 0002 03 13736",
        ]
        for (index, name) in sockets.enumerated() {
            lines.append("0000000000000000: 00000002 00000000 00010000 0001 01 \(34_000 + index) @\(name)")
            lines.append("0000000000000000: 00000003 00000000 00000000 0001 03 \(35_000 + index) @\(name)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
