//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
@testable import Lantern
import LanternHost
import LanternKit
import Testing

/// Who delivers a push, and how the answer comes back (docs/protocol.md §7.6).
@MainActor
@Suite("Push")
struct PushTests {

    // MARK: The route, by platform and capability

    @Test func anAppThatDeliversItselfIsAskedToAndTakesFCMPayloads() {
        let android = AppInfo.fixture(platform: .android, isSimulator: true, capabilities: [AppCapability.pushDelivery])
        let session = Session(info: android)
        #expect(session.pushRoute == .app)
        #expect(session.push.format == .fcm)
        #expect(session.canSendPush)
    }

    @Test func aSimulatorAppGetsItsPushFromSimctl() {
        let session = Session(info: .fixture(simulatorUDID: "SIM-UDID"))
        #expect(session.pushRoute == .simulator(udid: "SIM-UDID"))
        #expect(session.push.format == .apns)
    }

    @Test func anIPhoneWouldNeedAPNs() {
        let session = Session(info: .fixture(isSimulator: false))
        #expect(session.pushRoute == nil)
        #expect(!session.canSendPush)
        session.sendPush(PushTemplate.all(for: .apns)[0].payload)
        #expect(session.push.sent.first?.result == .failed("Lantern can send pushes to Simulator and Android apps only."))
    }

    @Test func theDemosFollowTheirPlatform() {
        #expect(Session(demo: DemoDevice(platform: .iOS)).pushRoute == .demo)
        #expect(Session(demo: DemoDevice(platform: .android)).pushRoute == .app)
    }

    // MARK: Sending

    @Test func anInvalidPayloadNeverLeavesTheMac() {
        let session = Session(info: .fixture(platform: .android, capabilities: [AppCapability.pushDelivery]))
        session.sendPush("{ not json")
        guard case .failed = session.push.sent.first?.result else {
            Issue.record("Expected a failure, got \(String(describing: session.push.sent.first?.result))")
            return
        }
    }

    @Test func anAndroidAppThatIsNotRunningCannotDeliver() {
        let session = Session(info: .fixture(platform: .android, capabilities: [AppCapability.pushDelivery]))
        session.sendPush(PushTemplate.all(for: .fcm)[0].payload)
        #expect(session.push.sent.first?.result
            == .failed("The app isn't running. Android apps deliver pushes themselves: open it and send again."))
    }

    /// The whole round trip with the Android demo, which answers `deliver` as the SDK does.
    @Test func theAppsDeliveryAnswerFinishesThePush() async {
        let session = Session(demo: DemoDevice(platform: .android))
        session.sendPush(PushTemplate.all(for: .fcm)[0].payload)
        #expect(session.push.sent.first?.result == .sending)

        let finished = await eventually { session.push.sent.first?.result != .sending }
        #expect(finished)
        guard case .delivered(let detail) = session.push.sent.first?.result else {
            Issue.record("Not delivered: \(String(describing: session.push.sent.first?.result))")
            return
        }
        #expect(detail?.hasPrefix("Shown as notification") == true)
        #expect(await eventually { session.push.status?.delivered.isEmpty == false })
    }

    // MARK: The store

    @Test func eachDeliveryOutcomeBecomesAResult() {
        let store = PushStore(format: .fcm)
        let handed = store.record("{}")
        let shown = store.record("{}")
        let failed = store.record("{}")

        store.apply(.delivery(PushDeliveryResult(id: handed, outcome: .messagingService(className: "coffee.brew.push.BrewMessagingService"))))
        store.apply(.delivery(PushDeliveryResult(id: shown, outcome: .localNotification(notificationID: "order:1"))))
        store.apply(.delivery(PushDeliveryResult(id: failed, outcome: .failed(reason: "POST_NOTIFICATIONS is denied"))))

        #expect(result(of: handed, in: store) == .delivered("Handed to BrewMessagingService"))
        #expect(result(of: shown, in: store) == .delivered("Shown as notification order:1"))
        #expect(result(of: failed, in: store) == .failed("POST_NOTIFICATIONS is denied"))
    }

    @Test func anAnswerForAPushNotSentHereIsIgnored() {
        let store = PushStore(format: .fcm)
        let id = store.record("{}")
        store.apply(.delivery(PushDeliveryResult(id: UUID(), outcome: .failed(reason: "someone else's"))))
        #expect(result(of: id, in: store) == .sending)
    }

    @Test func expiringFailsOnlyAPushStillWaiting() {
        let store = PushStore(format: .fcm)
        let waiting = store.record("{}")
        let answered = store.record("{}")
        store.finish(answered, with: .delivered(nil))

        store.expire(waiting, reason: "No answer")
        store.expire(answered, reason: "No answer")
        #expect(result(of: waiting, in: store) == .failed("No answer"))
        #expect(result(of: answered, in: store) == .delivered(nil))
    }

    /// What the MCP tool waits on: an Android app's answer, which arrives after the send.
    @Test func anOutcomeIsAwaitedUntilTheAppAnswers() async {
        let store = PushStore(format: .fcm)
        let id = store.record("{}")
        async let outcome = store.outcome(of: id)
        #expect(await eventually { store.outcomeWaiterCount == 1 })

        store.apply(.delivery(PushDeliveryResult(id: id, outcome: .localNotification(notificationID: "lantern:1"))))

        #expect(await outcome == .delivered("Shown as notification lantern:1"))
        #expect(await store.outcome(of: id) == .delivered("Shown as notification lantern:1"), "a settled push answers at once")
    }

    /// A push dropped from the history before its answer still ends every wait for it.
    @Test func anOutcomeWaitEndsWhenThePushIsDropped() async {
        let store = PushStore(format: .apns)
        let first = store.record("{}")
        async let outcome = store.outcome(of: first)
        #expect(await eventually { store.outcomeWaiterCount == 1 })

        for _ in 0..<100 { _ = store.record("{}") }

        #expect(await outcome == .failed("Dropped from the Sent list before it was answered."))
    }

    @Test func theHistoryKeepsTheLatestHundred() {
        let store = PushStore(format: .apns)
        let first = store.record("{}")
        for _ in 0..<100 { _ = store.record("{}") }
        #expect(store.sent.count == 100)
        #expect(result(of: first, in: store) == nil)
    }

    private func result(of id: SentPush.ID, in store: PushStore) -> SentPush.Result? {
        store.sent.first { $0.id == id }?.result
    }
}
