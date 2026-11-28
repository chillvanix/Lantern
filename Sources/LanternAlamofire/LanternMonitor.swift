//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Alamofire
import Foundation
import Lantern
import os

/// Records Alamofire traffic in Lantern by observing it — nothing is re-routed.
///
/// ```swift
/// #if DEBUG
/// let session = Session(eventMonitors: [LanternMonitor()])
/// #else
/// let session = Session()
/// #endif
/// ```
///
/// Unlike `URLProtocol` interception, the request is still performed by your own
/// `Session`, so `ServerTrustManager` pinning, authentication challenges and upload
/// progress all behave exactly as without Lantern. Every attempt is recorded separately,
/// so retries by a `RequestInterceptor` show up as their own rows.
///
/// Don't combine it with `interceptsAllSessions` (or `Lantern.instrument` on the same
/// configuration), or each request is recorded twice.
public final class LanternMonitor: EventMonitor {
    public let queue = DispatchQueue(label: "dev.lantern.alamofire", qos: .utility)

    /// One recorded entry per `URLSessionTask` (a retried request gets a new task).
    private let recorded = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Lantern.RecordedRequest]())

    public init() {}

    public func request(_ request: Request, didCreateTask task: URLSessionTask) {
        guard let urlRequest = task.originalRequest ?? request.request else { return }
        guard let entry = Lantern.recordRequest(urlRequest, body: Self.body(of: request, urlRequest)) else { return }
        recorded.withLock { $0[ObjectIdentifier(task)] = entry }
    }

    public func request(_ request: Request, didCompleteTask task: URLSessionTask, with error: AFError?) {
        guard let entry = recorded.withLock({ $0.removeValue(forKey: ObjectIdentifier(task)) }) else { return }
        Lantern.recordResponse(entry, response: task.response, body: (request as? DataRequest)?.data, error: error)
    }

    /// Upload requests carry their body in `uploadable`, not in the `URLRequest`.
    private static func body(of request: Request, _ urlRequest: URLRequest) -> Data? {
        if let body = urlRequest.httpBody { return body }
        if let upload = request as? UploadRequest, case .data(let data)? = upload.uploadable { return data }
        return nil
    }
}
