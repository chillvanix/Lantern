//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// Connects an MCP client to the running Lantern app.
///
/// MCP clients start a server as a child process and talk to it over stdin and stdout; the
/// server Lantern runs lives in the app, behind a Unix socket. The bridge relays lines between
/// the two and adds only what a relay can't do without:
///
/// - **Lantern isn't running.** Messages are answered by a local ``MCPServer`` with no
///   inspector: the client can still initialize and list tools, and each call gets a tool
///   error saying to open Lantern. The next message tries the app again.
/// - **Lantern quits mid-call.** Requests the app never answered get an error response, so
///   the client isn't left waiting.
public actor MCPBridge {
    private let socketPath: String
    private let client: LineChannel
    private let offline: MCPServer
    private var app: LineChannel?
    /// Requests relayed to the app and not answered yet.
    private var awaitingApp: Set<JSONRPC.RequestID> = []

    /// - Parameters:
    ///   - client: The MCP client's side, normally stdin and stdout.
    ///   - version: Reported by the offline server.
    public init(client: LineChannel, socketPath: String = MCPEndpoint.socketPath(), version: String) {
        self.client = client
        self.socketPath = socketPath
        self.offline = MCPServer(inspector: nil, version: version, send: client.send)
    }

    /// Relays until the client closes its side.
    public func run() async {
        do {
            for try await line in client.lines {
                await relayFromClient(line)
            }
        } catch {
            // An unreadable client stream ends the session like a closed one.
        }
        app?.close()
    }

    private func relayFromClient(_ line: Data) async {
        if app == nil { app = connectToApp() }
        guard let app else {
            await offline.receive(line)
            return
        }
        if case .request(let id, _, _)? = try? JSONRPC.Incoming.parse(line) {
            awaitingApp.insert(id)
        }
        app.send(line)
    }

    private func connectToApp() -> LineChannel? {
        guard let descriptor = try? UnixSocket.connect(to: socketPath) else { return nil }
        let channel = LineChannel(readDescriptor: descriptor, writeDescriptor: descriptor, ownsDescriptors: true, label: "app")
        Task { await relayFromApp(channel) }
        return channel
    }

    private func relayFromApp(_ channel: LineChannel) async {
        do {
            for try await line in channel.lines {
                if case .response(let id)? = try? JSONRPC.Incoming.parse(line) {
                    awaitingApp.remove(id)
                }
                client.send(line)
            }
        } catch {
            // Treated like the app closing the connection.
        }
        appDidClose(channel)
    }

    private func appDidClose(_ channel: LineChannel) {
        guard app === channel else { return }
        app = nil
        let error = JSONRPC.ErrorObject.internalError("Lantern quit before answering. Open Lantern.app again and retry.")
        for id in awaitingApp {
            client.send(JSONRPC.response(id: id, error: error))
        }
        awaitingApp = []
    }
}
