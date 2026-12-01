//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import ObjectiveC
import os

/// Installs ``LanternURLProtocol`` into the URL loading system.
///
/// `URLProtocol.registerClass` only reaches `URLSession.shared`. Sessions the app creates
/// itself take `protocolClasses` from their configuration, so with `allSessions` the
/// `URLSession(configuration:…)` factories are wrapped to hand the new session a copy of its
/// configuration with the protocol prepended. Wrapping session creation rather than the
/// `URLSessionConfiguration.default` getter also catches configurations the app reassigned
/// `protocolClasses` on, or built some other way; Alamofire and Moya sessions included.
/// It is opt-in because the re-issued requests bypass the original sessions' delegates
/// (and so their pinning).
enum NetworkInterceptor {
    private static let state = OSAllocatedUnfairLock(initialState: (swizzled: false, allSessions: false))

    /// Whether every session created from now on is instrumented. ``Lantern/track(_:body:)``
    /// stands down then, or each request would be listed twice.
    static var coversAllSessions: Bool { state.withLock { $0.allSessions } }

    static func install(allSessions: Bool, maximumBodySize: Int, redactedHeaders: Set<String>) {
        NetworkRecorder.shared.configure(isEnabled: true, maximumBodySize: maximumBodySize, redactedHeaders: redactedHeaders)
        URLProtocol.registerClass(LanternURLProtocol.self)
        // The wrappers stay once installed (swizzling can't be undone safely); this flag
        // decides whether they instrument anything.
        state.withLock { $0.allSessions = allSessions }
        if allSessions {
            wrapSessionFactories()
        }
    }

    /// Recording stops; the protocol stays registered but declines every request.
    static func disable() {
        NetworkRecorder.shared.configure(isEnabled: false)
    }

    static func instrument(_ configuration: URLSessionConfiguration) {
        var classes = configuration.protocolClasses ?? []
        guard !classes.contains(where: { $0 == LanternURLProtocol.self }) else { return }
        // Ahead of Apple's built-in protocols, but behind the app's own (stubs set on the
        // configuration): Lantern re-issues on `URLSession.shared`, which doesn't carry a
        // configuration's protocol list, so going first would send stubbed requests to the network.
        let index = classes.firstIndex(where: isSystemProtocol) ?? classes.endIndex
        classes.insert(LanternURLProtocol.self, at: index)
        configuration.protocolClasses = classes
    }

    private static func isSystemProtocol(_ protocolClass: AnyClass) -> Bool {
        Bundle(for: protocolClass).bundleIdentifier?.hasPrefix("com.apple.") == true
    }

    /// The configuration a new session gets: an instrumented copy, so the app's own object
    /// stays as it left it. Background sessions run in another process, which never loads
    /// URL protocols; they keep theirs.
    static func instrumentedCopy(of configuration: URLSessionConfiguration?) -> URLSessionConfiguration? {
        guard coversAllSessions, let configuration, configuration.identifier == nil,
              let copy = configuration.copy() as? URLSessionConfiguration else { return configuration }
        instrument(copy)
        return copy
    }

    private static func wrapSessionFactories() {
        let alreadyDone = state.withLock { state in
            defer { state.swizzled = true }
            return state.swizzled
        }
        guard !alreadyDone else { return }
        // Swift's `URLSession(configuration:)` and `URLSession(configuration:delegate:delegateQueue:)`
        // are these class factory methods.
        wrapFactory(NSSelectorFromString("sessionWithConfiguration:"))
        wrapFactory3(NSSelectorFromString("sessionWithConfiguration:delegate:delegateQueue:"))
    }

    private static func wrapFactory(_ selector: Selector) {
        guard let method = class_getClassMethod(URLSession.self, selector) else { return }
        typealias Factory = @convention(c) (AnyClass, Selector, URLSessionConfiguration?) -> URLSession
        let original = unsafeBitCast(method_getImplementation(method), to: Factory.self)
        let wrapper: @convention(block) (AnyClass, URLSessionConfiguration?) -> URLSession = { cls, configuration in
            original(cls, selector, instrumentedCopy(of: configuration))
        }
        method_setImplementation(method, imp_implementationWithBlock(wrapper))
    }

    private static func wrapFactory3(_ selector: Selector) {
        guard let method = class_getClassMethod(URLSession.self, selector) else { return }
        typealias Factory = @convention(c) (AnyClass, Selector, URLSessionConfiguration?, AnyObject?, OperationQueue?) -> URLSession
        let original = unsafeBitCast(method_getImplementation(method), to: Factory.self)
        typealias Block = @convention(block) (AnyClass, URLSessionConfiguration?, AnyObject?, OperationQueue?) -> URLSession
        let wrapper: Block = { cls, configuration, delegate, queue in
            original(cls, selector, instrumentedCopy(of: configuration), delegate, queue)
        }
        method_setImplementation(method, imp_implementationWithBlock(wrapper))
    }
}
