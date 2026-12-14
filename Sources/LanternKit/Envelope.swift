//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// Identifies the plugin a message belongs to. Plugins are open-ended, so this is a
/// string-backed struct rather than an enum: a newer SDK can ship a plugin the Mac app
/// doesn't know yet, and the app simply ignores its envelopes.
public struct PluginID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
}

/// A typed message pair for one plugin: what the host (Mac) sends and what the device answers.
public protocol Channel {
    static var id: PluginID { get }
    associatedtype HostMessage: Codable & Sendable
    associatedtype DeviceMessage: Codable & Sendable
}

/// The unit that travels over the wire: a plugin id plus that plugin's JSON-encoded message.
///
/// Binary layout of a frame (see ``WireFrame``):
///
///     ┌──────────────┬────────────┬───────────────┬──────────────┐
///     │ UInt32 BE    │ UInt8      │ plugin id     │ body (JSON)  │
///     │ frame length │ id length  │ UTF-8 bytes   │              │
///     └──────────────┴────────────┴───────────────┴──────────────┘
public struct Envelope: Sendable, Equatable {
    public let plugin: PluginID
    public let body: Data

    public init(plugin: PluginID, body: Data) {
        self.plugin = plugin
        self.body = body
    }

    public init<C: Channel>(_ channel: C.Type, host message: C.HostMessage) throws {
        self.init(plugin: C.id, body: try WireCoding.encoder.encode(message))
    }

    public init<C: Channel>(_ channel: C.Type, device message: C.DeviceMessage) throws {
        self.init(plugin: C.id, body: try WireCoding.encoder.encode(message))
    }

    public func hostMessage<C: Channel>(of channel: C.Type) throws -> C.HostMessage {
        try WireCoding.decoder.decode(C.HostMessage.self, from: body)
    }

    public func deviceMessage<C: Channel>(of channel: C.Type) throws -> C.DeviceMessage {
        try WireCoding.decoder.decode(C.DeviceMessage.self, from: body)
    }
}

/// The JSON rules of every message body; docs/protocol/encoding.md spells them out for other languages.
public enum WireCoding {
    // JSONEncoder/Decoder are thread-safe for encode/decode calls once configured.
    public static let encoder = makeEncoder()

    /// An encoder with the wire's rules. The wire itself uses no formatting; the protocol
    /// fixtures are written sorted and indented, so they read well and diff cleanly.
    public static func makeEncoder(formatting: JSONEncoder.OutputFormatting = []) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = formatting
        encoder.dateEncodingStrategy = .millisecondsSince1970
        // A NaN or ±Infinity in one defaults value must not make the whole snapshot unencodable.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "+Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return encoder
    }

    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "+Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return decoder
    }()
}

/// Length-prefixed framing over a TCP stream.
public enum WireFrame {
    public static let headerSize = 4
    /// Frames above this size are treated as a protocol violation and close the connection.
    public static let maximumLength = 64 * 1024 * 1024
    /// Hosts only send small commands; apps reject anything bigger from them.
    public static let maximumHostMessageLength = 1024 * 1024

    public enum Error: Swift.Error, Equatable {
        case malformed
        case tooLarge(Int)
    }

    public static func encode(_ envelope: Envelope) -> Data {
        let id = Data(envelope.plugin.rawValue.utf8.prefix(255))
        var payloadLength = UInt32(1 + id.count + envelope.body.count).bigEndian
        var frame = Data(capacity: headerSize + Int(UInt32(bigEndian: payloadLength)))
        withUnsafeBytes(of: &payloadLength) { frame.append(contentsOf: $0) }
        frame.append(UInt8(id.count))
        frame.append(id)
        frame.append(envelope.body)
        return frame
    }

    /// Reads the payload length from a 4-byte header.
    public static func payloadLength(header: Data, maximum: Int = maximumLength) throws -> Int {
        guard header.count == headerSize else { throw Error.malformed }
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0 else { throw Error.malformed }
        guard length <= maximum else { throw Error.tooLarge(length) }
        return length
    }

    /// Decodes the payload that follows the header.
    public static func decode(payload: Data) throws -> Envelope {
        let bytes = [UInt8](payload)
        guard let idLength = bytes.first.map(Int.init), bytes.count >= 1 + idLength else { throw Error.malformed }
        guard let id = String(bytes: bytes[1..<(1 + idLength)], encoding: .utf8) else { throw Error.malformed }
        return Envelope(plugin: PluginID(rawValue: id), body: Data(bytes[(1 + idLength)...]))
    }
}

public extension Array {
    /// Splits into consecutive chunks whose estimated sizes stay within `budget`
    /// (a single oversized element gets a chunk of its own). Used to keep history
    /// messages well under the frame limit.
    func chunked(budget: Int, size: (Element) -> Int) -> [[Element]] {
        var chunks: [[Element]] = []
        var current: [Element] = []
        var used = 0
        for element in self {
            let cost = size(element)
            if !current.isEmpty, used + cost > budget {
                chunks.append(current)
                current = []
                used = 0
            }
            current.append(element)
            used += cost
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }
}
