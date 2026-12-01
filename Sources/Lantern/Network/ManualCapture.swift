//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import os

extension Lantern {
    /// A request reported with Lantern/recordRequest(_:body:); pass it back when it finishes.
    public struct RecordedRequest: Sendable, Hashable {
        let id: UUID
    }

    /// Reports a request made outside `URLProtocol` interception — gRPC, a custom stack.
    /// For anything built on `URLSession` tasks, track(_:body:) is simpler. Recording
    /// respects the same body-size limit and header redaction as everything else.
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

    // MARK: - URLSession tasks

    private enum Tracked {
        /// Listed as soon as it was created.
        case recorded(RecordedRequest)
        /// With every session intercepted, the task most likely goes through Lantern's own
        /// protocol and shows up there; it's listed when it finishes only if it didn't.
        case deferred(URLRequest, body: Data?, startDate: Date)
    }

    /// Tasks started with track(_:body:), until they finish.
    private static let trackedTasks = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Tracked]())

    /// Starts recording a `URLSessionTask` that a networking library performs with its own
    /// session — nothing is re-routed, so pinning, authentication and progress behave as
    /// without Lantern. Call it when the task is created; finish with
    /// track(_:finishedWith:error:). For Alamofire this is a ten-line `EventMonitor`; see the
    /// README.
    ///
    /// - Parameter body: The request body when it isn't in the task's request — upload
    ///   tasks carry theirs separately.
    ///
    /// With ``Configuration/interceptsAllSessions`` the library's session is normally
    /// recorded (and can be mocked) through `URLProtocol` already. Tasks that went that way
    /// aren't listed a second time; the rest (a session created before `start()`, a
    /// background session) appear once they finish.
    public static func track(_ task: URLSessionTask, body: Data? = nil) {
        guard NetworkRecorder.shared.isEnabled, let request = task.originalRequest ?? task.currentRequest else { return }
        let entry: Tracked
        if NetworkInterceptor.coversAllSessions {
            entry = .deferred(request, body: body, startDate: .now)
        } else {
            guard let recorded = recordRequest(request, body: body) else { return }
            entry = .recorded(recorded)
        }
        trackedTasks.withLock { $0[ObjectIdentifier(task)] = entry }
    }

    /// Completes a task started with track(_:body:), taking the response from the task.
    ///
    /// - Parameter body: The response body your library received, if it keeps one.
    public static func track(_ task: URLSessionTask, finishedWith body: Data?, error: (any Error)?) {
        guard let entry = trackedTasks.withLock({ $0.removeValue(forKey: ObjectIdentifier(task)) }) else { return }
        switch entry {
        case .recorded(let recorded):
            recordResponse(recorded, response: task.response, body: body, error: error)
        case .deferred(let request, let requestBody, let startDate):
            guard !InterceptedTasks.contains(task), let recorded = recordRequest(request, body: requestBody) else { return }
            NetworkRecorder.shared.transactions.update(recorded.id) { $0.startDate = startDate }
            recordResponse(recorded, response: task.response, body: body, error: error)
        }
    }
}

/// Tasks whose requests ``LanternURLProtocol`` handled, held weakly: how track(_:finishedWith:error:)
/// tells a library's task it already listed from one it didn't.
enum InterceptedTasks {
    private static let tasks = OSAllocatedUnfairLock(uncheckedState: NSHashTable<URLSessionTask>.weakObjects())

    static func insert(_ task: URLSessionTask) {
        tasks.withLockUnchecked { $0.add(task) }
    }

    static func contains(_ task: URLSessionTask) -> Bool {
        tasks.withLockUnchecked { $0.contains(task) }
    }
}
