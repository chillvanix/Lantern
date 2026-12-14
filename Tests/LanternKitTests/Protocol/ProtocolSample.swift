//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import Testing

/// One message as the Swift models produce it, paired with the fixture file it must match.
///
/// The fixture's name is derived, never typed: `<plugin>.<host|device>.<case>[.<variant>]`,
/// where `<case>` is the message's own top-level JSON key. A sample can't be filed under
/// the wrong case, and the coverage test can read the cases straight from the names.
struct ProtocolSample: Sendable, CustomTestStringConvertible {
    enum Direction: String, Sendable {
        /// Sent by the host (the Mac app) to an app.
        case host
        /// Sent by an app to a host.
        case device
    }

    let plugin: PluginID
    let direction: Direction
    let caseName: String
    let variant: String?
    /// Encodes the model with the given encoder.
    let encode: @Sendable (JSONEncoder) throws -> Data
    /// Decodes a body as this sample's message type and encodes the result again: what
    /// comes out equals what went in only if decoding lost nothing.
    let reencode: @Sendable (Data) throws -> Data

    var name: String { [plugin.rawValue, direction.rawValue, caseName, variant].compactMap(\.self).joined(separator: ".") }
    var testDescription: String { name }

    static func host<C: Channel>(_ channel: C.Type, _ message: C.HostMessage, variant: String? = nil) -> ProtocolSample {
        ProtocolSample(
            plugin: C.id, direction: .host, message: message, variant: variant,
            reencode: { try WireCoding.encoder.encode(WireCoding.decoder.decode(C.HostMessage.self, from: $0)) }
        )
    }

    static func device<C: Channel>(_ channel: C.Type, _ message: C.DeviceMessage, variant: String? = nil) -> ProtocolSample {
        ProtocolSample(
            plugin: C.id, direction: .device, message: message, variant: variant,
            reencode: { try WireCoding.encoder.encode(WireCoding.decoder.decode(C.DeviceMessage.self, from: $0)) }
        )
    }

    private init<Message: Encodable & Sendable>(
        plugin: PluginID, direction: Direction, message: Message, variant: String?,
        reencode: @escaping @Sendable (Data) throws -> Data
    ) {
        self.plugin = plugin
        self.direction = direction
        self.variant = variant
        self.encode = { encoder in try encoder.encode(message) }
        self.reencode = reencode
        self.caseName = Self.topLevelKey(of: message)
    }

    /// Every message is an object with exactly one key, the case's name (see docs/protocol/encoding.md).
    private static func topLevelKey(of message: some Encodable) -> String {
        guard let data = try? WireCoding.encoder.encode(message),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object.count == 1, let key = object.keys.first
        else { preconditionFailure("A message must encode as an object with one key") }
        return key
    }
}
