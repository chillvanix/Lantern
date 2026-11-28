//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

extension Lantern {
    /// A request reported with Lantern/recordRequest(_:body:); pass it back when it finishes.
    public struct RecordedRequest: Sendable, Hashable {
        let id: UUID
    }

    /// Reports a request made outside `URLProtocol` interception — an Alamofire
    /// `EventMonitor` (see `LanternAlamofire`), gRPC, a custom stack. Recording respects the
    /// same body-size limit and header redaction as everything else.
    ///
    /// - Returns: `nil` when network recording is off (Lantern not started, or the
    ///   `.network` feature disabled).
    public static func recordRequest(_ request: URLRequest, body: Data? = nil) -> RecordedRequest? {
        let recorder = NetworkRecorder.shared
        guard recorder.isEnabled else { return nil }
        let body = body ?? request.httpBody
        let id = recorder.begin(request, bodyPrefix: body.map { Data($0.prefix(recorder.maximumBodySize)) }, bodySize: body?.count ?? 0)
        return RecordedRequest(id: id)
    }

    /// Completes a request reported with recordRequest(_:body:).
    public static func recordResponse(_ request: RecordedRequest, response: URLResponse?, body: Data?, error: (any Error)?) {
        let recorder = NetworkRecorder.shared
        if let response {
            recorder.receive(request.id, response: response)
        }
        recorder.finish(
            request.id,
            bodyPrefix: body.map { Data($0.prefix(recorder.maximumBodySize)) } ?? Data(),
            bodySize: body?.count ?? 0,
            mimeType: response?.mimeType,
            error: error
        )
    }
}
