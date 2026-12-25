//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import os

/// Sits in front of every intercepted HTTP(S) request: records it, then performs it on
/// `URLSession.shared` and forwards the bytes back to the original client — or, when a
/// ``MockRule`` from the host matches, answers with that rule and never touches the network.
///
/// Threading: the URL loading system calls `startLoading`/`stopLoading` on a client
/// thread with a running run loop, and expects every `client` callback on that same
/// thread. Delegate callbacks arrive on the session's queue, so each one is hopped back
/// with `CFRunLoopPerformBlock`, and a long body read happens on a background queue and
/// hops back the same way. As a result *all* mutable state below is touched on the client
/// thread only — that is what makes `@unchecked Sendable` honest here.
final class LanternURLProtocol: URLProtocol, @unchecked Sendable {
    /// Marks requests we re-issue ourselves, so they aren't intercepted twice.
    private static let handledKey = "dev.lantern.handled"
    /// Request bodies larger than this are spooled to a temporary file instead of memory.
    private static let inMemoryBodyLimit = 8 * 1024 * 1024

    /// Where the body comes from when the session asks for it again (a 307, an auth retry).
    enum BodySource {
        case data(Data)
        case file(URL)

        var freshStream: InputStream? {
            switch self {
            case .data(let data): InputStream(data: data)
            case .file(let url): InputStream(url: url)
            }
        }
    }

    /// How long a handed-over redirect has to be followed before the 3xx goes to the app.
    static let redirectDecisionGrace: TimeInterval = 0.25

    private var clientRunLoop: CFRunLoop?
    private var runLoopModes: [CFString] = []
    private var transactionID: UUID?
    private var dataTask: URLSessionDataTask?
    private var captureLimit = 0
    private var captured = Data()
    private var receivedBytes = 0
    private var mimeType: String?
    private var isStopped = false
    /// Calls to the client made after a redirect was handed over; see `willRedirect`.
    /// Non-nil exactly while the system's decision about that redirect is outstanding.
    private var heldAfterRedirect: [(LanternURLProtocol) -> Void]?
    private var redirectTarget: URL?
    /// A matched mock rule waiting out its delay.
    private var pendingMock: MockRule?
    /// Set once before the task starts, read by the session when it needs the body again.
    private(set) var bodySource: BodySource?

    override static func canInit(with request: URLRequest) -> Bool {
        guard
            NetworkRecorder.shared.isEnabled,
            let scheme = request.url?.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            // A WebSocket's handshake: the system asks about `ws://` as `http://`. Performed as an
            // ordinary request it never becomes a socket, and the app's connection fails.
            request.value(forHTTPHeaderField: "Sec-WebSocket-Key") == nil
        else { return false }
        return property(forKey: handledKey, in: request) == nil
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let runLoop = CFRunLoopGetCurrent()
        clientRunLoop = runLoop
        runLoopModes = [CFRunLoopMode.defaultMode.rawValue]
        if let mode = CFRunLoopCopyCurrentMode(runLoop), mode != CFRunLoopMode.defaultMode {
            runLoopModes.append(mode.rawValue)
        }
        captureLimit = NetworkRecorder.shared.maximumBodySize
        if let task { InterceptedTasks.insert(task) }

        guard let mutable = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        URLProtocol.setProperty(true, forKey: Self.handledKey, in: mutable)
        let base = mutable as URLRequest

        if let body = base.httpBody {
            bodySource = .data(body)
            begin(base, bodyPrefix: body.prefix(captureLimit), bodySize: body.count)
        } else if let stream = request.httpBodyStream {
            // Bodies usually reach URLProtocol as a stream (the copy's stream is unreadable, so
            // drain the original). That can take a while for a big upload, and the protocol
            // thread is shared by every intercepted request — so read on a background queue.
            let input = Unchecked(stream)
            let limits = (prefix: captureLimit, memory: Self.inMemoryBodyLimit)
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let drained = StreamDrain(input.value, prefixLimit: limits.prefix, inMemoryLimit: limits.memory)
                onClientThread { $0.didDrainBody(drained, base: base) }
            }
        } else {
            begin(base, bodyPrefix: nil, bodySize: 0)
        }
    }

    override func stopLoading() {
        if heldAfterRedirect != nil, let transactionID {
            // Stopped while a handed-over redirect waits for its decision: the system is
            // following it. Close the hop as a redirect now; cancelling the inner task below
            // would otherwise end it as "cancelled", or not, depending on whether the 3xx
            // body had finished arriving.
            NetworkRecorder.shared.finishRedirect(
                transactionID, to: redirectTarget, bodyPrefix: captured, bodySize: receivedBytes, mimeType: mimeType
            )
            self.transactionID = nil
        }
        if pendingMock != nil, let transactionID {
            // Cancelled while a mock waited out its delay: end the row like any cancelled request.
            pendingMock = nil
            NetworkRecorder.shared.finish(transactionID, bodyPrefix: Data(), bodySize: 0, mimeType: nil, error: URLError(.cancelled))
            if case .file(let file) = bodySource { try? FileManager.default.removeItem(at: file) }
        }
        isStopped = true
        dataTask?.cancel()
        dataTask = nil
    }

    private func didDrainBody(_ drained: StreamDrain, base: URLRequest) {
        guard !isStopped else {
            if let file = drained.file { try? FileManager.default.removeItem(at: file) }
            return
        }
        if let error = drained.error {
            // Sending what was read so far would pass a cut body off as the whole one.
            if let file = drained.file { try? FileManager.default.removeItem(at: file) }
            transactionID = NetworkRecorder.shared.begin(base, bodyPrefix: drained.prefix, bodySize: drained.size)
            return didComplete(error)
        }
        var outgoing = base
        if let file = drained.file {
            bodySource = .file(file)
            outgoing.httpBodyStream = InputStream(url: file)
        } else {
            bodySource = .data(drained.data)
            // Setting httpBody replaces the stream; assigning `httpBodyStream = nil` afterwards would wipe the body.
            outgoing.httpBody = drained.data
        }
        begin(outgoing, bodyPrefix: drained.prefix, bodySize: drained.size)
    }

    private func begin(_ outgoing: URLRequest, bodyPrefix: Data?, bodySize: Int) {
        if let rule = ResponseMocks.shared.match(outgoing), let url = outgoing.url {
            transactionID = NetworkRecorder.shared.begin(outgoing, bodyPrefix: bodyPrefix, bodySize: bodySize, mockRuleID: rule.id)
            pendingMock = rule
            guard rule.delay > 0 else { return answer(with: rule, url: url) }
            DispatchQueue.global().asyncAfter(deadline: .now() + rule.delay) { [self] in
                onClientThread { $0.answer(with: rule, url: url) }
            }
            return
        }
        transactionID = NetworkRecorder.shared.begin(outgoing, bodyPrefix: bodyPrefix, bodySize: bodySize)
        dataTask = ProxySession.shared.start(outgoing, for: self)
    }

    /// Plays a mock rule back through the same path a real response takes, so the client
    /// and the recorder can't tell the difference. A 3xx in a rule is delivered as is, not
    /// followed: it's what the rule asked the app to get.
    private func answer(with rule: MockRule, url: URL) {
        guard !isStopped, pendingMock?.id == rule.id else { return }
        pendingMock = nil
        guard let response = ResponseMocks.response(for: rule, url: url) else {
            return didComplete(URLError(.badServerResponse))
        }
        if request.httpShouldHandleCookies {
            // A real response's cookies are stored by `URLSession.shared` on the way.
            HTTPCookieStorage.shared.setCookies(ResponseMocks.cookies(in: response, url: url), for: url, mainDocumentURL: request.mainDocumentURL)
        }
        didReceive(response)
        if !rule.body.isEmpty { didLoad(rule.body) }
        didComplete(nil)
    }

    // MARK: - From ProxySession (any thread) → client thread

    fileprivate func proxyDidReceive(_ response: URLResponse) {
        onClientThread { $0.didReceive(response) }
    }

    fileprivate func proxyDidLoad(_ data: Data) {
        onClientThread { $0.didLoad(data) }
    }

    fileprivate func proxyDidComplete(_ error: (any Error)?) {
        onClientThread { $0.didComplete(error) }
    }

    fileprivate func proxyWillRedirect(_ response: HTTPURLResponse, to request: URLRequest) {
        onClientThread { $0.willRedirect(response, to: request) }
    }

    private func onClientThread(_ work: @escaping @Sendable (LanternURLProtocol) -> Void) {
        guard let clientRunLoop else { return }
        CFRunLoopPerformBlock(clientRunLoop, runLoopModes as CFArray) { work(self) }
        CFRunLoopWakeUp(clientRunLoop)
    }

    // MARK: - Client thread

    private func didReceive(_ response: URLResponse) {
        mimeType = response.mimeType
        if let transactionID { NetworkRecorder.shared.receive(transactionID, response: response) }
        toClient { $0.client?.urlProtocol($0, didReceive: response, cacheStoragePolicy: .notAllowed) }
    }

    private func didLoad(_ data: Data) {
        // Keep only what will be shown; count the rest.
        if captured.count < captureLimit {
            captured.append(data.prefix(captureLimit - captured.count))
        }
        receivedBytes += data.count
        toClient { $0.client?.urlProtocol($0, didLoad: data) }
    }

    /// Hands the redirect to the URL loading system instead of following it here, so the
    /// app's own redirect handling (a delegate stopping at a 302, an OAuth `myapp://`
    /// callback) works as without Lantern.
    ///
    /// The system answers only by what it does next. If it follows the redirect it stops
    /// this instance and the follow-up request comes back through `canInit` as its own row.
    /// If the app's delegate refused, nothing happens: the 3xx is what the app should get.
    /// So the rest of this load (the 3xx response) is held for a grace period first —
    /// handing it over at once races the system's decision, and a followed redirect would
    /// sometimes end with the bare 3xx. Stopping takes 2 ms at most under load.
    ///
    /// The same signal decides how the hop is recorded: stopped within the grace period →
    /// a followed redirect (`redirectedTo` set, never an error); not stopped → the refused
    /// 3xx, completed like any response. One case can't be told apart: the app cancelling
    /// its task inside that same quarter second looks exactly like the system following the
    /// redirect, so that hop shows as redirected rather than cancelled.
    private func willRedirect(_ response: HTTPURLResponse, to request: URLRequest) {
        guard !isStopped, let copy = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else { return }
        // Record the 3xx now: when the redirect is followed, this load is stopped before
        // the session would report the response by itself.
        mimeType = response.mimeType
        if let transactionID { NetworkRecorder.shared.receive(transactionID, response: response) }
        redirectTarget = request.url
        URLProtocol.removeProperty(forKey: Self.handledKey, in: copy)
        // 307/308 resend the body, but the original stream has been read. Hand the new
        // request a body it can actually send (a spooled upload is read back into memory
        // for this one hop, since its file goes away with this instance).
        if [307, 308].contains(response.statusCode), let bodySource {
            switch bodySource {
            case .data(let data): copy.httpBody = data
            case .file(let file): copy.httpBody = (try? Data(contentsOf: file)) ?? Data()
            }
        }
        heldAfterRedirect = []
        client?.urlProtocol(self, wasRedirectedTo: copy as URLRequest, redirectResponse: response)
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.redirectDecisionGrace) { [self] in
            onClientThread { $0.releaseHeldCalls() }
        }
    }

    private func didComplete(_ error: (any Error)?) {
        if case .file(let file) = bodySource { try? FileManager.default.removeItem(at: file) }
        if let transactionID {
            NetworkRecorder.shared.finish(transactionID, bodyPrefix: captured, bodySize: receivedBytes, mimeType: mimeType, error: error)
        }
        toClient { protocolInstance in
            if let error {
                protocolInstance.client?.urlProtocol(protocolInstance, didFailWithError: error)
            } else {
                protocolInstance.client?.urlProtocolDidFinishLoading(protocolInstance)
            }
        }
    }

    private func toClient(_ call: @escaping (LanternURLProtocol) -> Void) {
        guard !isStopped else { return }
        if heldAfterRedirect != nil {
            heldAfterRedirect?.append(call)
        } else {
            call(self)
        }
    }

    /// No one stopped this load within the grace period, so the redirect was refused:
    /// the app gets the 3xx after all.
    private func releaseHeldCalls() {
        guard let held = heldAfterRedirect else { return }
        heldAfterRedirect = nil
        guard !isStopped else { return }
        held.forEach { $0(self) }
    }
}

/// Performs intercepted requests on `URLSession.shared`, with a per-task delegate that
/// routes callbacks back to the protocol instance owning each task.
///
/// The shared session (rather than a private one) means URL protocols the app registered
/// itself — request stubs in tests, say — still see the request, and cookies and caching
/// behave as for `URLSession.shared`.
private final class ProxySession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = ProxySession()

    private let owners = OSAllocatedUnfairLock(uncheckedState: [Int: LanternURLProtocol]())

    func start(_ request: URLRequest, for owner: LanternURLProtocol) -> URLSessionDataTask {
        let task = URLSession.shared.dataTask(with: request)
        owners.withLockUnchecked { $0[task.taskIdentifier] = owner }
        task.delegate = self
        task.resume()
        return task
    }

    private func owner(of task: URLSessionTask) -> LanternURLProtocol? {
        owners.withLockUnchecked { $0[task.taskIdentifier] }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        owner(of: dataTask)?.proxyDidReceive(response)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        owner(of: dataTask)?.proxyDidLoad(data)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let owner = owner(of: task) else { return completionHandler(request) }
        owner.proxyWillRedirect(response, to: request)
        completionHandler(nil) // finish this task with the 3xx; the client re-issues
    }

    /// The session needs the body again (307/308, an authentication retry).
    func urlSession(
        _ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping @Sendable (InputStream?) -> Void
    ) {
        completionHandler(owner(of: task)?.bodySource?.freshStream)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let owner = owners.withLockUnchecked { $0.removeValue(forKey: task.taskIdentifier) }
        owner?.proxyDidComplete(error)
    }
}

/// Moves a non-Sendable value across one well-defined hand-off.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Reads a request body stream once: keeps a prefix for display, the whole body in memory
/// when small, otherwise spills to a temporary file.
struct StreamDrain {
    private(set) var prefix = Data()
    private(set) var data = Data()
    private(set) var file: URL?
    private(set) var size = 0
    /// Why the body couldn't be read to its end, or kept.
    private(set) var error: (any Error)?

    init(_ stream: InputStream, prefixLimit: Int, inMemoryLimit: Int) {
        stream.open()
        defer { stream.close() }
        let chunkSize = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { buffer.deallocate() }
        var handle: FileHandle?
        defer { try? handle?.close() }

        // `hasBytesAvailable` can be false right after `open()`; read until EOF instead.
        while true {
            let count = stream.read(buffer, maxLength: chunkSize)
            guard count > 0 else {
                if count < 0 { error = stream.streamError ?? URLError(.requestBodyStreamExhausted) }
                break
            }
            let chunk = Data(bytes: buffer, count: count)
            size += count
            if prefix.count < prefixLimit {
                prefix.append(chunk.prefix(prefixLimit - prefix.count))
            }
            if handle == nil, data.count + count > inMemoryLimit {
                let url = FileManager.default.temporaryDirectory.appending(path: "lantern-upload-\(UUID().uuidString)")
                if FileManager.default.createFile(atPath: url.path, contents: data), let opened = try? FileHandle(forWritingTo: url) {
                    _ = try? opened.seekToEnd()
                    handle = opened
                    file = url
                    data = Data()
                }
            }
            if let handle {
                do {
                    try handle.write(contentsOf: chunk)
                } catch { // the disk is full, say
                    self.error = error
                    break
                }
            } else {
                data.append(chunk)
            }
        }
    }
}
