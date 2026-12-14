//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

// lantern-mcp: the stdio MCP server an agent starts. It relays to the running Lantern app,
// which does the work (see MCPBridge). Shipped inside Lantern.app, in Contents/MacOS:
//
//     claude mcp add --scope user lantern -- /Applications/Lantern.app/Contents/MacOS/lantern-mcp
//
// stdout carries the protocol and nothing else; diagnostics would go to stderr.

import Darwin
import Foundation
import LanternMCP

// A client that quits mid-answer must not take this process down with SIGPIPE.
signal(SIGPIPE, SIG_IGN)

// Inside Lantern.app, `Bundle.main` is the app, so the version matches the app's.
let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
let stdio = LineChannel(readDescriptor: STDIN_FILENO, writeDescriptor: STDOUT_FILENO, ownsDescriptors: false, label: "stdio")
await MCPBridge(client: stdio, version: version).run()
// Returning exits the process: the last answers must be written first.
await stdio.flush()
