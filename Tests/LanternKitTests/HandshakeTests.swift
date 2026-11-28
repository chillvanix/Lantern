//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternKit

@Suite("Handshake")
struct HandshakeTests {
    @Test func versionsMustMatch() {
        #expect(Handshake.isCompatible(host: 2, app: 2))
        #expect(!Handshake.isCompatible(host: 2, app: 1))
        #expect(!Handshake.isCompatible(host: 2, app: 3))
    }

    @Test func adviceNamesTheSideThatIsBehind() {
        let olderApp = Incompatibility(appName: "Brew", bundleID: "b", sdkVersion: "0.1.0", appProtocolVersion: 1, hostProtocolVersion: 2)
        let newerApp = Incompatibility(appName: "Brew", bundleID: "b", sdkVersion: "0.9.0", appProtocolVersion: 3, hostProtocolVersion: 2)
        #expect(olderApp.advice.contains("Update the package in the app"))
        #expect(newerApp.advice.contains("Update the Lantern Mac app"))
    }

    @Test func incompatibilityTravelsInAnEnvelope() throws {
        let value = Incompatibility(appName: "Brew", bundleID: "dev.brew", sdkVersion: "0.1.0", appProtocolVersion: 1, hostProtocolVersion: 2)
        let envelope = try Envelope(AppChannel.self, device: .incompatible(value))
        let decoded = try WireFrame.decode(payload: WireFrame.encode(envelope).dropFirst(WireFrame.headerSize))
        guard case .incompatible(let roundTripped) = try decoded.deviceMessage(of: AppChannel.self) else {
            Issue.record("Wrong message")
            return
        }
        #expect(roundTripped == value)
    }
}
