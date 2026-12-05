//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import Synchronization

/// One Android device behind adb, simulated for Lantern's agent: answers the shell commands
/// ``AndroidAgentLauncher`` runs from a model of the device and its apps, the way the real
/// commands print (captured from an API 36 emulator), and records every command.
final class FakeAgentDevice: CommandRunner {
    struct App {
        var isDebuggable = true
        /// `nil` for an app without native code (`primaryCpuAbi=null`).
        var abi: String? = "arm64-v8a"
        var isRunning = false
        var launcherActivity: String? = ".MainActivity"
    }

    struct Model {
        var serial = "emulator-5554"
        var release = "16"
        var apiLevel = 36
        var cpuABI = "x86_64"
        var apps: [String: App] = [:]
        /// What `am start` prints after its usual lines, e.g. an `Error:` line.
        var startError: String?
        /// `adb push` fails, as when the device runs out of space.
        var pushFails = false
        /// Where `run-as` says the app's data directory is.
        var dataDirectory = "/data/user/0"
    }

    private struct State {
        var model: Model
        var commands: [[String]] = []
    }

    static let executable = URL(filePath: "/fake/platform-tools/adb")

    private let state: Mutex<State>

    init(_ model: Model = Model()) {
        state = Mutex(State(model: model))
    }

    var adb: ADB { ADB(executable: Self.executable, runner: self) }
    var serial: String { state.withLock { $0.model.serial } }

    func update(_ change: (inout Model) -> Void) {
        state.withLock { change(&$0.model) }
    }

    var commands: [[String]] { state.withLock { $0.commands } }

    /// The shell commands only, as the device's shell received them.
    var shellCommands: [String] {
        commands.compactMap { $0.count == 4 && $0[2] == "shell" ? $0[3] : nil }
    }

    /// Where each `adb push` copied a file to.
    var pushedPaths: [String] {
        commands.compactMap { $0.count == 5 && $0[2] == "push" ? $0[4] : nil }
    }

    // MARK: - CommandRunner

    func run(_ executable: URL, arguments: [String], timeout: Duration) async throws -> CommandResult {
        state.withLock { state in
            state.commands.append(arguments)
            guard arguments.count >= 4, arguments[0] == "-s", arguments[1] == state.model.serial else {
                return CommandResult(status: 1, output: "", error: "adb: device not found")
            }
            switch arguments[2] {
            case "push": return state.model.pushFails
                ? CommandResult(status: 1, output: "", error: "adb: error: failed to copy: No space left on device")
                : CommandResult(status: 0, output: "1 file pushed.\n")
            case "shell": return Self.shell(arguments[3], model: state.model)
            default: return CommandResult(status: 1, output: "", error: "unknown command")
            }
        }
    }

    private static func shell(_ command: String, model: Model) -> CommandResult {
        let words = command.split(separator: " ").map(String.init)
        let printed = { (output: String) in CommandResult(status: 0, output: output) }
        switch words.first {
        case "getprop" where command.contains("ro.build.version.release"):
            return printed("\(model.release)\n\(model.apiLevel)\n")
        case "getprop" where command.contains("ro.product.cpu.abi"):
            return printed("\(model.cpuABI)\n")
        case "dumpsys":
            return printed(dump(of: words[2], in: model))
        case "cmd":
            let name = words.last ?? ""
            guard let activity = model.apps[name]?.launcherActivity else { return printed("No activity found\n") }
            return printed("priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false\n\(name)/\(activity)\n")
        case "pidof":
            return printed(model.apps[words[1]]?.isRunning == true ? "4242\n" : "")
        case "run-as":
            guard model.apps[words[1]]?.isDebuggable == true else {
                return CommandResult(status: 1, output: "", error: "run-as: package not debuggable: \(words[1])")
            }
            return printed("\(model.dataDirectory)/\(words[1])\n")
        case "am" where words[1] == "start":
            let lines = ["Starting: Intent { cmp=… }", "Status: ok"] + (model.startError.map { [$0] } ?? [])
            return printed(lines.joined(separator: "\n") + "\n")
        case "am", "rm":
            return printed("")
        case "for":
            return printed(model.apps.keys.sorted().map { name in
                let app = model.apps[name]!
                return "\(name) \(app.isDebuggable ? "debuggable" : "-") \(app.isRunning ? "running" : "-")\n"
            }.joined())
        default:
            return CommandResult(status: 127, output: "", error: "/system/bin/sh: \(words.first ?? ""): inaccessible or not found")
        }
    }

    /// `dumpsys package`, trimmed to what matters: activity resolvers naming other packages
    /// first, then the package's own section.
    private static func dump(of packageName: String, in model: Model) -> String {
        guard let app = model.apps[packageName] else { return "Unable to find package: \(packageName)\n" }
        let flags = app.isDebuggable ? "DEBUGGABLE HAS_CODE ALLOW_CLEAR_USER_DATA" : "HAS_CODE ALLOW_CLEAR_USER_DATA"
        return """
            Activity Resolver Table:
              Non-Data Actions:
                  android.intent.action.MAIN:
                    6f1e0aa com.android.launcher3/.Launcher filter 9a3c1d2
            Packages:
              Package [\(packageName)] (7d41993):
                versionCode=1 minSdk=26 targetSdk=36
                primaryCpuAbi=\(app.abi ?? "null")
                secondaryCpuAbi=null
                pkgFlags=[ \(flags) ]

            """
    }
}
