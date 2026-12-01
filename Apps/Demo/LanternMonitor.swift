//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

// The README's Alamofire snippet, verbatim: copy this file into your app. It lives here so
// CI compiles it against Alamofire and Lantern and the snippet can't go stale.

#if DEBUG && !NO_LANTERN
import Alamofire
import Foundation
import Lantern

/// Shows an Alamofire `Session`'s traffic in Lantern: `Session(eventMonitors: [LanternMonitor()])`.
/// Alamofire still performs every request itself, so pinning, authentication and retries
/// behave exactly as without Lantern.
final class LanternMonitor: EventMonitor {
    let queue = DispatchQueue(label: "lantern.monitor", qos: .utility)

    func request(_ request: Request, didCreateTask task: URLSessionTask) {
        // Upload bodies aren't part of the task's URLRequest.
        let upload = (request as? UploadRequest)?.uploadable
        Lantern.track(task, body: { if case .data(let data)? = upload { data } else { nil } }())
    }

    func request(_ request: Request, didCompleteTask task: URLSessionTask, with error: AFError?) {
        Lantern.track(task, finishedWith: (request as? DataRequest)?.data, error: error)
    }
}
#endif
