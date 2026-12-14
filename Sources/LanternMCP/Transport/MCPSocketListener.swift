//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Darwin
import Dispatch
import Foundation

/// Accepts bridge connections on the Unix socket and hands each one over as a ``LineChannel``.
public final class MCPSocketListener: Sendable {
    public let path: String
    private let source: any DispatchSourceRead

    /// Binds the socket (creating its folder if needed) and starts accepting. Throws when
    /// another Lantern already serves at `path`, or something that isn't a socket is there.
    ///
    /// Connections from another user are closed at once; the file's permissions already keep
    /// them out, so this is defence in depth.
    public init(path: String = MCPEndpoint.socketPath(), onConnection: @escaping @Sendable (LineChannel) -> Void) throws {
        try FileManager.default.createDirectory(
            at: URL(filePath: path).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let listening = try UnixSocket.listen(at: path)
        let descriptor = listening.socket
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: DispatchQueue(label: "dev.lantern.mcp.accept"))
        self.path = path
        self.source = source
        source.setEventHandler {
            let client = accept(descriptor, nil, nil)
            guard client >= 0 else { return }
            guard UnixSocket.peerUserID(of: client) == getuid() else {
                Darwin.close(client)
                return
            }
            UnixSocket.disableSIGPIPE(client)
            onConnection(LineChannel(readDescriptor: client, writeDescriptor: client, ownsDescriptors: true, label: "client"))
        }
        source.setCancelHandler {
            Darwin.close(descriptor)
            unlink(path)
            // Last: the next Lantern may take the path only once this one has let go of it.
            Darwin.close(listening.lock)
        }
        source.resume()
    }

    /// Stops accepting and removes the socket file. Connections already open stay open.
    public func stop() {
        source.cancel()
    }

    deinit {
        source.cancel()
    }
}

extension MCPServer {
    /// Serves one client over a channel until it disconnects, then cancels its calls in progress.
    public static func serve(_ channel: LineChannel, inspector: (any LanternInspector)?, version: String) async {
        let server = MCPServer(inspector: inspector, version: version, send: channel.send)
        do {
            for try await line in channel.lines {
                await server.receive(line)
            }
        } catch {
            // A broken or oversized message: the connection is unusable; the client reconnects.
        }
        await server.cancelAll()
        channel.close()
    }
}
