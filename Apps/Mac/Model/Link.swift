//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// One connection attempt to a place an app might be listening. It becomes part of a
/// ``Session`` only after the app's hello arrives; until then nothing it says is trusted
/// or shown, and if no hello comes the link is dropped.
@MainActor
final class Link {
    enum Route: Hashable {
        /// A loopback port on this Mac: Simulator apps and Mac apps.
        case simulator(port: UInt16)
        /// A loopback port on a cabled device, through usbmuxd.
        case usb(deviceID: Int, port: UInt16)

        var title: String {
            switch self {
            case .simulator: "This Mac"
            case .usb: "USB"
            }
        }

        var symbol: String {
            switch self {
            case .simulator: "desktopcomputer"
            case .usb: "cable.connector"
            }
        }
    }

    let route: Route
    let connection: WireConnection
    private(set) weak var session: Session?
    private(set) var receivedHello = false

    /// Returns the session that adopts this link, or `nil` to reject it.
    var onHello: ((Link, AppInfo) -> Session?)?
    /// The app (or this Mac app) speaks a different protocol version.
    var onIncompatible: ((Link, Incompatibility) -> Void)?
    var onClose: ((Link, String?) -> Void)?

    private var pending: [Envelope] = []
    private var eventsTask: Task<Void, Never>?
    private var helloTimeout: Task<Void, Never>?

    init(route: Route, connection: WireConnection) {
        self.route = route
        self.connection = connection
    }

    func start() {
        let connection = connection
        eventsTask = Task { [weak self] in
            await connection.start()
            for await event in connection.events {
                self?.handle(event)
            }
        }
        helloTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !self.receivedHello else { return }
            self.cancel()
        }
    }

    func send(_ envelope: Envelope) {
        connection.post(envelope)
    }

    func cancel() {
        let connection = connection
        Task { await connection.cancel() }
    }

    private func handle(_ event: WireConnection.Event) {
        switch event {
        case .ready:
            send(try? Envelope(AppChannel.self, host: .hello(
                hostName: Host.current().localizedName ?? "Mac",
                protocolVersion: LanternService.protocolVersion
            )))
        case .message(let envelope):
            if let session {
                session.receive(envelope)
            } else if envelope.plugin == .app, let message = try? envelope.deviceMessage(of: AppChannel.self) {
                receivedHello = true
                helloTimeout?.cancel()
                let info: AppInfo
                switch message {
                case .incompatible(let incompatibility):
                    onIncompatible?(self, incompatibility)
                    return cancel()
                case .hello(let hello) where !Handshake.isCompatible(host: LanternService.protocolVersion, app: hello.protocolVersion):
                    // An app that skipped the check (or an older SDK): refuse here instead.
                    onIncompatible?(self, Incompatibility(
                        appName: hello.appName, bundleID: hello.bundleID, sdkVersion: hello.sdkVersion,
                        appProtocolVersion: hello.protocolVersion, hostProtocolVersion: LanternService.protocolVersion
                    ))
                    return cancel()
                case .hello(let hello):
                    info = hello
                }
                guard let session = onHello?(self, info) else { return cancel() }
                self.session = session
                session.receive(envelope)
                pending.forEach(session.receive)
                pending = []
            } else if pending.count < 64 {
                // History can race ahead of the hello by a frame or two; anything beyond that isn't a Lantern app.
                pending.append(envelope)
            } else {
                cancel()
            }
        case .closed(let reason):
            helloTimeout?.cancel()
            session?.linkDidClose(self, reason: reason)
            onClose?(self, reason)
        }
    }

    private func send(_ envelope: Envelope?) {
        if let envelope { connection.post(envelope) }
    }
}
