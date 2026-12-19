//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
@testable import LanternHost
import Testing

@Suite("Updates")
struct UpdatesTests {
    @Test func versionsCompareNumberByNumber() throws {
        let version = { (string: String) throws -> ReleaseVersion in try #require(ReleaseVersion(string)) }
        #expect(try version("0.6.1") < version("0.7.0"))
        #expect(try version("0.9.2") < version("0.10.0"))
        #expect(try version("v1.0") == version("1.0.0"))
        #expect(try !(version("0.6.1") < version("0.6.1")))
        #expect(try version("v0.6.1").description == "0.6.1")
    }

    @Test func whatIsNotAVersion() {
        #expect(ReleaseVersion("development") == nil)
        #expect(ReleaseVersion("") == nil)
        #expect(ReleaseVersion("1..2") == nil)
        #expect(ReleaseVersion("1.0-beta") == nil)
    }

    @Test func latestReleaseFromGitHub() throws {
        let json = Data("""
            {"tag_name": "v0.7.0", "html_url": "https://github.com/chillvanix/Lantern/releases/tag/v0.7.0", "draft": false}
            """.utf8)
        let release = try #require(LatestRelease(gitHubJSON: json))
        #expect(release.version == ReleaseVersion("0.7.0"))
        #expect(release.page.absoluteString == "https://github.com/chillvanix/Lantern/releases/tag/v0.7.0")
        #expect(LatestRelease(gitHubJSON: Data(#"{"message": "Not Found"}"#.utf8)) == nil)
        #expect(LatestRelease(gitHubJSON: Data(#"{"tag_name": "nightly", "html_url": "https://x"}"#.utf8)) == nil)
    }

    @Test func checksAtMostOnceADay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(UpdateSchedule.isDue(lastCheck: nil, now: now))
        #expect(!UpdateSchedule.isDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        #expect(UpdateSchedule.isDue(lastCheck: now.addingTimeInterval(-UpdateSchedule.interval), now: now))
        #expect(UpdateSchedule.isDue(lastCheck: now.addingTimeInterval(3600), now: now))
    }

    // MARK: Homebrew

    /// A Homebrew prefix in a temporary folder, with a cask receipt like Homebrew 7 writes.
    private func prefix(tap: String = "chillvanix/tap", appdir: String? = "/Applications", brew: Bool = true) throws -> URL {
        let prefix = FileManager.default.temporaryDirectory.appending(path: "brew-\(UUID().uuidString)")
        let metadata = prefix.appending(path: "Caskroom/lantern/.metadata")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        try Data(#"{"installed_on_request": true, "source": {"tap": "\#(tap)", "version": "0.6.1"}}"#.utf8)
            .write(to: metadata.appending(path: "INSTALL_RECEIPT.json"))
        if let appdir {
            try Data(#"{"default": {"appdir": "\#(appdir)", "fontdir": "~/Library/Fonts"}, "env": {}}"#.utf8)
                .write(to: metadata.appending(path: "config.json"))
        }
        if brew {
            let bin = prefix.appending(path: "bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: bin.appending(path: "brew").path, contents: Data("#!/bin/sh\n".utf8),
                                           attributes: [.posixPermissions: 0o755])
        }
        return prefix
    }

    private let installedApp = URL(filePath: "/Applications/Lantern.app")

    @Test func findsTheCaskFromThisTap() throws {
        let prefix = try prefix()
        defer { try? FileManager.default.removeItem(at: prefix) }
        let install = HomebrewInstall.find(appURL: installedApp, prefixes: [prefix])
        #expect(install?.brew == prefix.appending(path: "bin/brew"))
    }

    @Test func homebrewsOwnLanternCaskIsAnotherApp() throws {
        let prefix = try prefix(tap: "homebrew/cask")
        defer { try? FileManager.default.removeItem(at: prefix) }
        #expect(HomebrewInstall.find(appURL: installedApp, prefixes: [prefix]) == nil)
    }

    @Test func aCopyHomebrewDoesntManageIsNotUpdatedByIt() throws {
        let prefix = try prefix()
        defer { try? FileManager.default.removeItem(at: prefix) }
        #expect(HomebrewInstall.find(appURL: URL(filePath: "/Users/me/DerivedData/Build/Lantern.app"), prefixes: [prefix]) == nil)
    }

    @Test func followsTheCasksAppDirectory() throws {
        let prefix = try prefix(appdir: "/Users/me/Applications")
        defer { try? FileManager.default.removeItem(at: prefix) }
        #expect(HomebrewInstall.find(appURL: installedApp, prefixes: [prefix]) == nil)
        #expect(HomebrewInstall.find(appURL: URL(filePath: "/Users/me/Applications/Lantern.app"), prefixes: [prefix]) != nil)
    }

    @Test func withoutAConfigTheAppIsInApplications() throws {
        let prefix = try prefix(appdir: nil)
        defer { try? FileManager.default.removeItem(at: prefix) }
        #expect(HomebrewInstall.find(appURL: installedApp, prefixes: [prefix]) != nil)
    }

    @Test func noBrewNoInstall() throws {
        let prefix = try prefix(brew: false)
        defer { try? FileManager.default.removeItem(at: prefix) }
        #expect(HomebrewInstall.find(appURL: installedApp, prefixes: [prefix]) == nil)
    }

    @Test func updateScriptUpgradesThisTapsCask() {
        #expect(HomebrewInstall.updateScript.contains("upgrade --cask chillvanix/tap/lantern"))
    }

    /// Runs the real script with a stand-in `brew` and `open`, which write down how they were called.
    @Test(arguments: [true, false])
    func updateScriptReopensTheAppAndReportsAFailure(brewSucceeds: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "update-\(UUID().uuidString)")
        let bin = folder.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let calls = folder.appending(path: "calls").path
        let tool = { (name: String, body: String) in
            FileManager.default.createFile(atPath: bin.appending(path: name).path,
                                           contents: Data("#!/bin/sh\necho \"\(name) $*\" >> '\(calls)'\n\(body)\n".utf8),
                                           attributes: [.posixPermissions: 0o755])
        }
        tool("brew", brewSucceeds ? "exit 0" : "echo 'Error: no network'; exit 1")
        tool("open", "")

        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.environment = ["LANTERN_OPEN": bin.appending(path: "open").path]
        let log = folder.appending(path: "update.log").path
        // PID 999999 isn't running: the script goes straight on.
        process.arguments = ["-c", HomebrewInstall.updateScript, "update", "999999", bin.appending(path: "brew").path, "/Applications/Lantern.app", log]
        try process.run()
        process.waitUntilExit()

        let lines = try String(contentsOfFile: calls, encoding: .utf8).split(separator: "\n")
        if brewSucceeds {
            #expect(lines == ["brew update --quiet", "brew upgrade --cask chillvanix/tap/lantern", "open /Applications/Lantern.app"])
        } else {
            #expect(lines == ["brew update --quiet", "open /Applications/Lantern.app --args -updateLog \(log)"])
            #expect(try String(contentsOfFile: log, encoding: .utf8).contains("Error: no network"))
        }
    }
}
