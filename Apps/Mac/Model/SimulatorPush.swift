//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// Delivers a push payload to an app in a booted Simulator with `xcrun simctl push`.
/// The notification goes through the real system path: banner, `willPresent`,
/// `didReceive`, launching a terminated app on tap.
enum SimulatorPush {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// APNs' limit for a regular push; simctl doesn't enforce it, real devices will.
    static let maximumPayloadSize = 4096

    static func send(_ payload: Data, bundleID: String, simulatorUDID: String) async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "lantern-push-\(UUID().uuidString).apns")
        try payload.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let result = try await Simctl.run(["push", simulatorUDID, bundleID, file.path])
        guard result.status == 0 else {
            throw Failure(message: explain(result.output, status: result.status))
        }
    }

    /// Checks a payload before sending: valid JSON object with an `aps` dictionary.
    static func validate(_ text: String) -> Result<Data, Failure> {
        let data = Data(text.utf8)
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            return .failure(Failure(message: "Not valid JSON"))
        }
        guard let payload = object as? [String: Any] else {
            return .failure(Failure(message: "The payload must be a JSON object"))
        }
        guard payload["aps"] is [String: Any] else {
            return .failure(Failure(message: "Missing the \"aps\" dictionary"))
        }
        return .success(data)
    }

    private static func explain(_ output: String, status: Int32) -> String {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("Unable to lookup in current state: Shutdown") || text.contains("Invalid device state") {
            return "The Simulator isn't booted."
        }
        if text.contains("Source is not authorized") {
            // simctl still hands the push to the app (willPresent runs), but nothing is shown or kept.
            return "The app hasn't been allowed to show notifications. Tap Allow in the Simulator (or Settings › Notifications) and send again."
        }
        if text.contains("No such file") || text.contains("not installed") {
            return "The app isn't installed on this Simulator."
        }
        if text.contains("unable to find utility") {
            return "Xcode not found. Install Xcode or run `xcode-select -s` to point at it."
        }
        return text.isEmpty ? "simctl exited with status \(status)" : text
    }
}
