//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Darwin
import Foundation

/// The few BSD socket calls the MCP transport needs, with errors that say what failed.
///
/// A Unix domain socket rather than a TCP port: a port on 127.0.0.1 is reachable by every
/// local process *and* by any web page the user opens (DNS rebinding, `fetch` to localhost),
/// while a socket file is reachable only through the file system, where permissions apply.
enum UnixSocket {
    struct Failure: LocalizedError, Equatable {
        let operation: String
        let path: String
        let code: Int32

        var errorDescription: String? {
            "Couldn't \(operation) \(path): \(String(cString: strerror(code)))."
        }
    }

    /// Another process (a second copy of Lantern) is already serving on the socket.
    struct InUse: LocalizedError {
        let path: String
        var errorDescription: String? { "Another Lantern is already serving MCP at \(path)." }
    }

    /// Creates a listening socket at `path`, readable and writable by this user only (0600).
    ///
    /// A stale file from a crashed run is replaced; a live one is left alone (``InUse``).
    static func listen(at path: String) throws -> Int32 {
        if FileManager.default.fileExists(atPath: path) {
            if let probe = try? connect(to: path) {
                Darwin.close(probe)
                throw InUse(path: path)
            }
            unlink(path)
        }
        let descriptor = try makeSocket(path: path)
        do {
            var address = try address(for: path)
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard bound == 0 else { throw Failure(operation: "bind", path: path, code: errno) }
            // Connecting needs write permission on the file. The user's umask already keeps
            // others out between bind and this chmod; 0600 makes it explicit, and every
            // accepted connection is checked again by user id (see `peerUserID`).
            guard chmod(path, 0o600) == 0 else { throw Failure(operation: "restrict permissions of", path: path, code: errno) }
            guard Darwin.listen(descriptor, 8) == 0 else { throw Failure(operation: "listen on", path: path, code: errno) }
            return descriptor
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    static func connect(to path: String) throws -> Int32 {
        let descriptor = try makeSocket(path: path)
        var address = try address(for: path)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else {
            let code = errno
            Darwin.close(descriptor)
            throw Failure(operation: "connect to", path: path, code: code)
        }
        return descriptor
    }

    /// The user id of the process at the other end of a connected socket.
    static func peerUserID(of descriptor: Int32) -> uid_t? {
        var user = uid_t()
        var group = gid_t()
        return getpeereid(descriptor, &user, &group) == 0 ? user : nil
    }

    /// Writing to a socket whose peer left must fail with EPIPE, not kill the process with SIGPIPE.
    static func disableSIGPIPE(_ descriptor: Int32) {
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func makeSocket(path: String) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure(operation: "create a socket for", path: path, code: errno) }
        disableSIGPIPE(descriptor)
        return descriptor
    }

    private static func address(for path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count <= capacity else { throw Failure(operation: "use", path: path, code: ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes.map { UInt8(bitPattern: $0) })
        }
        return address
    }
}
