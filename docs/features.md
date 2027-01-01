# What Lantern shows

[← Lantern](../README.md)

| | |
|---|---|
| **Defaults** | Every key in `UserDefaults` with its real type (`Bool` vs `Int` vs `Double` stay distinct). Updates live as the app writes. Edit, add or delete values; booleans toggle right in the table. App Group suites (widgets, extensions) are found from the app's entitlements. |
| **Network** | Every `URLSession` request — including sessions the app builds itself. Status, timing, size, headers, pretty-printed and coloured JSON, image previews, one-click **copy as cURL**. Lantern keeps the newest 5,000 requests of a session, and up to 256 MB of their bodies. |
| **Mocks** | Answer requests with your own response, like Charles's Map Local: right-click a request › **Mock This Response…**, change the status, headers or body, add a delay. URL patterns with `*`, per-app rules that survive relaunches, and the network is never asked. **Mocks** in the sidebar lists the rules: turn them on and off, reorder, edit. Works for `URLSession`, Alamofire and Moya, with or without the SDK. |
| **Logs** | One console for `Lantern.log(...)`, the app's `os.Logger` / `NSLog` output, and everything printed to stdout/stderr — `print()`, swift-log, Kermit in KMP apps. Filter by level, category, source; follow mode. The list shows the newest 2,000 matches; a button at its top shows earlier ones. |
| **Push** | Send push notifications to a Simulator app without a backend: a payload editor with templates (alert, deep link, silent, actions, rich, time-sensitive, threads), size and `aps` validation, and the real delivery path via `simctl push` — banner, `willPresent`, `didReceive`, even launching a terminated app on tap. See what's in the app's Notification Center and its permission state. Physical devices (via APNs) are on the roadmap. |
| **Files** | Browse the sandbox and App Group containers, preview JSON / images / property lists / text / hex, save files to your Mac, delete them. On a Simulator, reveal the container in Finder. |
| **Database** | Every SQLite database in the sandbox and App Groups (Core Data, SwiftData, GRDB, plain SQLite), found by its header whatever the file is called. Tables and views with their columns and row counts; click a table for its rows, or write any read-only SQL (⌘↩), see each row in full (blobs previewed), copy the result as TSV or JSON. Live: when the app writes, row counts update and a quick statement runs again by itself (a slow one, or any on a database without a write-ahead log, shows **The data changed — Refresh** instead). In a Simulator the Mac reads the files from the app's container itself, so nothing runs in the app and the databases stay readable after it quits or crashes; on a device the SDK reads them. Read-only: statements that would change data are refused. |
| **Overview** | App, device and connection at a glance, with counters that jump to the right tool. |
| **Agents (MCP)** | An MCP server for Claude Code and other agents: everything above, readable and actionable through 28 tools. See [mcp.md](mcp.md). |

Sessions survive disconnects, so after a crash the logs and requests leading up to it stay readable. When you relaunch from Xcode, Lantern follows you to the new session: the same tool, filters, database and open folder.

⌘1–⌘8 switch between the tools; ⌘F searches the text you're in (a response, a file, a payload), or else the list.
