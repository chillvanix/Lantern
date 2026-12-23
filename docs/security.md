# Security

[← Lantern](../README.md)

A debugging backdoor is still a backdoor, so Lantern is built to be safe to leave wired up.

**Nothing on the network can reach it.** By default the SDK listens on `127.0.0.1` only. The Mac reaches a Simulator app through the loopback interface the Simulator shares with it, and a physical device through **usbmuxd** — the same cable tunnel Xcode uses — which connects to the device's own loopback. The test suite checks that the listener refuses connections on the machine's network address.

**No Wi-Fi, on purpose.** Lantern never advertises itself on the network. A wireless mode would need Info.plist keys and a local-network permission prompt in every app that adopts it — and a listener the whole café can see. A cable is a fair price for neither.

**It won't ship.** `Lantern.start()` is a no-op in App Store builds, always. Release, TestFlight, Ad Hoc and Enterprise builds need an explicit `allowsReleaseBuilds: true` (for a staging target), and it never starts inside Xcode Previews or test hosts.

**Nothing before a handshake.** After connecting, the host must say hello with its protocol version. Until it does, the app sends nothing and ignores every command; after 3 seconds it hangs up. A version mismatch gets an explicit `incompatible` reply, and the Mac shows which side to update.

**Agents reach it only as you.** The MCP server listens on a Unix socket in `~/Library/Application Support/Lantern/` with mode `0600`, and checks each connection's user id; a web page or another user's process can't reach it, which a localhost port couldn't promise.

**Mocks can't outlive the Mac.** Mock rules exist only in memory, per connected host, and are dropped the moment that host disconnects; the app never stores them. Statuses and delays are clamped to sane ranges.

**Databases are read-only.** The Database tab and the `database_*` tools read an app's databases through a connection that can't change them and refuse any statement that could write, `ATTACH` (it would reach files outside the app's containers, any SQLite file of yours for a Simulator app read on the Mac) and pragmas that set something (some set process-wide state in the app). Each statement gets its own connection, closed when it ends, and stops after 5 seconds, or 1 second on a database without a write-ahead log, where a reader holds the app's commits back for as long as it reads.

**Defensive on both ends.** Hosts can send at most 1 MB per message to an app; file paths are resolved with symlinks and anything outside the sandbox is refused; the Mac app ignores a link until it receives a valid hello, never traps on duplicate ids in device data, and caps the size of images it decodes. Sensitive headers are redacted by default.

**The doorbell carries nothing.** Lantern for Mac also listens on `127.0.0.1:47209`: an app in a Simulator connects there and hangs up as soon as it listens, so Lantern finds it at once. No data is read; a connection only makes Lantern probe the app ports sooner, as it does ten times a second anyway.

**Threat model, honestly:** on a device, another app could connect to the loopback port while a debug build is running. On a Mac, so can any local process. Both need code already running on your machine, and only debug builds are affected.
