//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternHost
import Testing

@Suite("Apps running in a Simulator")
struct SimulatorProcessesTests {
    /// Trimmed from a real `simctl spawn … launchctl list` on iOS 27.2.
    private let output = """
        PID\tStatus\tLabel
        19016\t0\tUIKitApplication:app.granu[c296][rb-legacy]
        -\t0\tUIKitApplication:com.example.quit[a1b2][rb-legacy]
        62817\t0\tUIKitApplication:dev.lantern.demo[b42b][rb-legacy]
        40930\t0\tUIKitApplication:com.apple.mobilecal[90b6][rb-legacy]
        512\t0\tcom.apple.SpringBoard
        -\t0\tcom.apple.backboardd
        """

    @Test func runningAppsAreTheUIKitJobsWithAProcess() {
        #expect(SimulatorProcesses.runningBundleIDs(inLaunchctlList: output) == ["app.granu", "dev.lantern.demo", "com.apple.mobilecal"])
    }

    @Test func nothingRunningOrNoOutputGivesNothing() {
        #expect(SimulatorProcesses.runningBundleIDs(inLaunchctlList: "").isEmpty)
        #expect(SimulatorProcesses.runningBundleIDs(inLaunchctlList: "PID\tStatus\tLabel\n-\t0\tUIKitApplication:a.b[1][rb-legacy]").isEmpty)
    }

    @Test func aSessionIsTheAppOnThatSimulatorOrOnAnyWhenItDoesntSay() {
        #expect(SimulatorProcesses.session(bundleID: "a.b", isSimulator: true, simulatorUDID: "S1", isApp: "a.b", on: "S1"))
        #expect(!SimulatorProcesses.session(bundleID: "a.b", isSimulator: true, simulatorUDID: "S2", isApp: "a.b", on: "S1"))
        #expect(!SimulatorProcesses.session(bundleID: "a.c", isSimulator: true, simulatorUDID: "S1", isApp: "a.b", on: "S1"))
        #expect(SimulatorProcesses.session(bundleID: "a.b", isSimulator: true, simulatorUDID: nil, isApp: "a.b", on: "S1"))
    }

    /// Regression: the same app on a cabled iPhone (or as a Mac app) has no Simulator ID either,
    /// and took the Simulator copy's place.
    @Test func aDeviceSessionIsNeverTheSimulatorApp() {
        #expect(!SimulatorProcesses.session(bundleID: "a.b", isSimulator: false, simulatorUDID: nil, isApp: "a.b", on: "S1"))
    }

    @Test func theAppFilterLooksAtNameAndBundleIDIgnoringCaseAndAccents() {
        #expect(SimulatorProcesses.app(named: "Café", bundleID: "com.x.cafe", matches: "cafe"))
        #expect(SimulatorProcesses.app(named: "Brew", bundleID: "coffee.brew.ios", matches: "COFFEE"))
        #expect(SimulatorProcesses.app(named: "Brew", bundleID: "coffee.brew.ios", matches: "  "))
        #expect(!SimulatorProcesses.app(named: "Brew", bundleID: "coffee.brew.ios", matches: "notes"))
    }
}
