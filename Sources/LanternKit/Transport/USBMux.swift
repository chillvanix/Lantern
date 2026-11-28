//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Network

/// A device attached to this Mac, as reported by usbmuxd.
public struct USBDevice: Sendable, Hashable, Identifiable {
    public let id: Int
    public let serialNumber: String
    /// "USB" or "Network" (Wi-Fi sync). Only USB devices can reach an app's loopback port.
    public let connectionType: String

    public var isUSB: Bool { connectionType == "USB" }
}

/// Talks to usbmuxd, the daemon Xcode and Finder use to reach iOS devices over a cable.
///
/// A `Connect` request turns the usbmuxd socket into a raw TCP tunnel to a port on the
/// device's loopback interface — which is where the Lantern SDK listens. No Wi-Fi and
/// no local-network permission on the device.
///
/// Wire format: a 16-byte little-endian header (length incl. header, version 1 = plist,
/// message type 8 = plist, tag) followed by an XML property list.
public enum USBMux {
    public static let socketPath = "/var/run/usbmuxd"
    public static var endpoint: NWEndpoint { .unix(path: socketPath) }

    public enum MuxError: Error, Equatable {
        case malformedReply
        case refused(code: Int)
    }

    static let headerSize = 16
    private static let plistVersion: UInt32 = 1
    private static let plistMessageType: UInt32 = 8

    // MARK: - Requests

    /// Lists attached devices.
    ///
    /// Polling uses a plain BSD socket: Network.framework logs a line per connection on
    /// Unix sockets ("TCP_INFO not supported"), which would flood the console every scan.
    public static func listDevices() throws -> [USBDevice] {
        try QuietSocket.withMux { socket in
            parseDeviceList(try socket.exchange(encode(request("ListDevices"), tag: 1)))
        }
    }

    /// Whether something listens on `port` on the device, without logging or keeping a tunnel.
    public static func isListening(deviceID: Int, port: UInt16) -> Bool {
        (try? QuietSocket.withMux { socket in
            var message = request("Connect")
            message["DeviceID"] = deviceID
            message["PortNumber"] = Int(port.bigEndian)
            return try socket.exchange(encode(message, tag: 2))["Number"] as? Int == 0
        }) ?? false
    }

    /// A connection to `port` on the device's loopback, tunnelled through usbmuxd.
    public static func connection(toDevice deviceID: Int, port: UInt16, via endpoint: NWEndpoint = USBMux.endpoint) -> WireConnection {
        WireConnection(to: endpoint, prelude: { io in
            var message = request("Connect")
            message["DeviceID"] = deviceID
            message["PortNumber"] = Int(port.bigEndian) // usbmuxd wants network byte order
            try await io.send(encode(message, tag: 2))
            let reply = try await readReply(io)
            guard let code = reply["Number"] as? Int else { throw MuxError.malformedReply }
            guard code == 0 else { throw MuxError.refused(code: code) }
        })
    }

    // MARK: - Codec

    static func request(_ type: String) -> [String: Any] {
        ["MessageType": type, "ClientVersionString": "Lantern \(LanternService.sdkVersion)", "ProgName": "Lantern"]
    }

    static func encode(_ message: [String: Any], tag: UInt32) throws -> Data {
        let payload = try PropertyListSerialization.data(fromPropertyList: message, format: .xml, options: 0)
        var data = Data(capacity: headerSize + payload.count)
        for field in [UInt32(headerSize + payload.count), plistVersion, plistMessageType, tag] {
            withUnsafeBytes(of: field.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(payload)
        return data
    }

    /// Returns the payload length announced by a header.
    static func payloadLength(header: Data) throws -> Int {
        guard header.count == headerSize else { throw MuxError.malformedReply }
        let total = header.prefix(4).enumerated().reduce(0) { $0 | (Int($1.element) << (8 * $1.offset)) }
        guard total >= headerSize, total - headerSize <= 1_048_576 else { throw MuxError.malformedReply }
        return total - headerSize
    }

    static func decode(payload: Data) throws -> [String: Any] {
        guard let message = try PropertyListSerialization.propertyList(from: payload, format: nil) as? [String: Any] else {
            throw MuxError.malformedReply
        }
        return message
    }

    static func parseDeviceList(_ reply: [String: Any]) -> [USBDevice] {
        (reply["DeviceList"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let id = entry["DeviceID"] as? Int, let properties = entry["Properties"] as? [String: Any] else { return nil }
            return USBDevice(
                id: id,
                serialNumber: properties["SerialNumber"] as? String ?? "",
                connectionType: properties["ConnectionType"] as? String ?? ""
            )
        }
    }

    private static func readReply(_ io: WireConnection.RawIO) async throws -> [String: Any] {
        let length = try payloadLength(header: try await io.receive(exactly: headerSize))
        return try decode(payload: try await io.receive(exactly: length))
    }
}

/// A blocking Unix-domain socket to usbmuxd for short request/response exchanges.
private struct QuietSocket {
    let descriptor: Int32

    static func withMux<T>(_ body: (QuietSocket) throws -> T) throws -> T {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw USBMux.MuxError.malformedReply }
        defer { close(descriptor) }
        var one: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(USBMux.socketPath.utf8CString)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.prefix(buffer.count).map { UInt8(bitPattern: $0) })
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw USBMux.MuxError.malformedReply }
        return try body(QuietSocket(descriptor: descriptor))
    }

    func exchange(_ message: Data) throws -> [String: Any] {
        try message.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = send(descriptor, buffer.baseAddress! + sent, buffer.count - sent, 0)
                guard count > 0 else { throw USBMux.MuxError.malformedReply }
                sent += count
            }
        }
        let length = try USBMux.payloadLength(header: try receive(USBMux.headerSize))
        return try USBMux.decode(payload: try receive(length))
    }

    private func receive(_ count: Int) throws -> Data {
        var data = Data(count: count)
        var received = 0
        try data.withUnsafeMutableBytes { buffer in
            while received < count {
                let result = recv(descriptor, buffer.baseAddress! + received, count - received, 0)
                guard result > 0 else { throw USBMux.MuxError.malformedReply }
                received += result
            }
        }
        return data
    }
}
