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
///
/// Lines are relayed unchanged, batches included: the bridge only reads them to keep count.
public actor MCPBridge {
    private let socketPath: String
    private let client: LineChannel
    private let offline: MCPServer
    private var app: LineChannel?
    /// Requests relayed to the app that the client still expects an answer to.
    private var unanswered = UnansweredRequests()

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
        unanswered.clientSent(line)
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
                unanswered.appSent(line)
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
        for id in unanswered.removeAll() {
            client.send(JSONRPC.response(id: id, error: error))
        }
    }
}

/// The requests a relay owes its client an answer for, read off the lines going each way.
/// A batch counts as the messages in it.
struct UnansweredRequests {
    private(set) var ids: Set<JSONRPC.RequestID> = []

    /// A line from the client: a request now awaits its answer, and a cancellation means
    /// the request it names won't get one (MCP), so the relay mustn't invent one later.
    mutating func clientSent(_ line: Data) {
        for message in Self.messages(in: line) {
            if case .request(let id, _, _) = message {
                ids.insert(id)
            } else if let cancelled = message.cancelledRequestID {
                ids.remove(cancelled)
            }
        }
    }

    /// A line from the server: a response settles its request.
    mutating func appSent(_ line: Data) {
        for case .response(let id?) in Self.messages(in: line) {
            ids.remove(id)
        }
    }

    private static func messages(in line: Data) -> [JSONRPC.Incoming] {
        (try? JSONRPC.Line.parse(line))?.messages ?? []
    }

    /// Every request still owed an answer, forgetting them.
    mutating func removeAll() -> Set<JSONRPC.RequestID> {
        defer { ids = [] }
        return ids
    }
}
