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
/// itself copy `protocolClasses` from their configuration, so with `allSessions` the
/// `URLSessionConfiguration.default` and `.ephemeral` getters are wrapped to prepend
/// the protocol — the same approach Pulse and Netfox take. It is opt-in because the
/// re-issued requests bypass the original sessions' delegates (and so their pinning).
enum NetworkInterceptor {
    private static let swizzled = OSAllocatedUnfairLock(initialState: false)

    static func install(allSessions: Bool, maximumBodySize: Int, redactedHeaders: Set<String>) {
        NetworkRecorder.shared.configure(isEnabled: true, maximumBodySize: maximumBodySize, redactedHeaders: redactedHeaders)
        URLProtocol.registerClass(LanternURLProtocol.self)
        if allSessions {
            swizzleConfigurationGetters()
        }
    }

    /// Recording stops; the protocol stays registered but declines every request.
    static func disable() {
        NetworkRecorder.shared.configure(isEnabled: false)
    }

    static func instrument(_ configuration: URLSessionConfiguration) {
        var classes = configuration.protocolClasses ?? []
        guard !classes.contains(where: { $0 == LanternURLProtocol.self }) else { return }
        classes.insert(LanternURLProtocol.self, at: 0)
        configuration.protocolClasses = classes
    }

    private static func swizzleConfigurationGetters() {
        let alreadyDone = swizzled.withLock { done in
            defer { done = true }
            return done
        }
        guard !alreadyDone else { return }
        for name in ["defaultSessionConfiguration", "ephemeralSessionConfiguration"] {
            wrapClassGetter(NSSelectorFromString(name))
        }
    }

    private static func wrapClassGetter(_ selector: Selector) {
        guard let method = class_getClassMethod(URLSessionConfiguration.self, selector) else { return }
        typealias Getter = @convention(c) (AnyClass, Selector) -> URLSessionConfiguration
        let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let wrapper: @convention(block) (AnyClass) -> URLSessionConfiguration = { cls in
            let configuration = original(cls, selector)
            instrument(configuration)
            return configuration
        }
        method_setImplementation(method, imp_implementationWithBlock(wrapper))
    }
}
