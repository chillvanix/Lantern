//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternHost

@Suite("Push payloads")
struct PushPayloadFormatTests {
    private func problem(_ format: PushPayloadFormat, _ text: String) -> String? {
        if case .failure(let problem) = format.validate(text) { return problem.message }
        return nil
    }

    @Test func apnsNeedsAnApsDictionary() {
        #expect(problem(.apns, #"{"aps":{"alert":"Hi"}}"#) == nil)
        #expect(problem(.apns, #"{"alert":"Hi"}"#) == "Missing the \"aps\" dictionary")
        #expect(problem(.apns, "[1]") == "The payload must be a JSON object")
        #expect(problem(.apns, "{") == "Not valid JSON")
    }

    @Test func fcmTakesTheMessageShapeOfDocsProtocol() {
        let message = #"""
            {"notification":{"title":"Ready","body":"Flat White"},"data":{"orderId":"51"},
             "android":{"priority":"high","notification":{"channel_id":"orders"}}}
            """#
        #expect(problem(.fcm, message) == nil)
        #expect(problem(.fcm, #"{"data":{"sync":"orders"}}"#) == nil)
    }

    @Test func fcmExplainsWhatIsWrong() {
        #expect(problem(.fcm, #"{"aps":{"alert":"Hi"}}"#)?.contains("Apple devices") == true)
        #expect(problem(.fcm, #"{"token":"abc","data":{"a":"b"}}"#) == "Unknown member \"token\": use notification, data and android")
        #expect(problem(.fcm, #"{"notification":"Hi"}"#) == "\"notification\" must be an object")
        #expect(problem(.fcm, #"{"data":{"count":3}}"#) == "FCM data values must be strings: \"count\" isn't")
        #expect(problem(.fcm, #"{"data":{"flag":true}}"#) == "FCM data values must be strings: \"flag\" isn't")
        #expect(problem(.fcm, #"{"data":{}}"#) == "Add a notification or some data")
        #expect(problem(.fcm, "{}") == "Add a notification or some data")
    }

    @Test func validPayloadsAreSentAsTyped() throws {
        let text = "{ \"data\" : { \"b\":\"2\", \"a\":\"1\" } }"
        #expect(try PushPayloadFormat.fcm.validate(text).get() == Data(text.utf8))
    }

    @Test func summariesNameThePush() {
        #expect(PushPayloadFormat.apns.summary(of: #"{"aps":{"alert":{"title":"Ready"}}}"#) == "Ready")
        #expect(PushPayloadFormat.apns.summary(of: #"{"aps":{"content-available":1}}"#) == "Silent push")
        #expect(PushPayloadFormat.apns.summary(of: #"{"aps":{"badge":3}}"#) == "Badge 3")
        #expect(PushPayloadFormat.fcm.summary(of: #"{"notification":{"body":"Flat White"}}"#) == "Flat White")
        #expect(PushPayloadFormat.fcm.summary(of: #"{"data":{"sync":"orders"}}"#) == "Data message")
        #expect(PushPayloadFormat.fcm.summary(of: "nonsense") == "Push")
    }
}
