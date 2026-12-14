# Handshake and versions

[← The Lantern wire protocol](README.md)

```
host → app   app: hello(hostName, protocolVersion)
app  → host  app: hello(AppInfo)                 versions equal
             then each plugin's initial state (see channels/)
app  → host  app: incompatible(Incompatibility)  versions differ — then the app closes
```

1. **The host speaks first.** As soon as the connection is up (for usbmuxd, after `Connect`
   succeeded), the host sends `app.hello(hostName, protocolVersion)`.
2. **The app stays silent until then.** Before a valid hello it sends nothing and ignores every
   other frame. A connection without a hello within **3 seconds** is closed. Port probes and
   stray local processes therefore never see a byte.
3. **Versions must be equal** while the protocol is below 1.0 (`Handshake.isCompatible`):
   - equal → the app replies `app.hello(AppInfo)`, then every enabled plugin sends its initial
     state ([Channels](README.md#channels)). The order between plugins is unspecified; within one plugin it is as listed.
   - different → the app replies `app.incompatible(Incompatibility)` and closes. The host shows
     `Incompatibility` (which side to update) and doesn't reconnect to that port while the
     app keeps listening there.
4. **The host checks too.** If an app replies `hello` with a different `protocolVersion` (an SDK
   that predates the check), the host treats it as incompatible and closes.
5. The host closes a connection that sends no hello within **5 seconds**. Up to 64 frames that
   arrive before the hello are buffered and applied after it; more than that, and the host
   closes: whatever it is, it isn't a Lantern app.
6. **History before live updates.** Live updates that happen while a new host is receiving its
   initial state are held back and sent after it, in order — so an update can never be
   overwritten by an older history chunk.

**What never changes.** `app.hello` (both directions) and `app.incompatible` are how two
versions discover they disagree, so their shape is frozen: fields may be added as optional,
never removed, renamed or retyped. In particular `AppInfo.protocolVersion`, `appName`,
`bundleID` and `sdkVersion` and every field of `Incompatibility` stay as they are. That's why
fields added to `AppInfo` are optional on the wire even when every current app sends them.

**When the version changes.** Any change an older peer can't decode — a new enum case, a new
required field, a changed type — bumps `LanternService.protocolVersion`. A new optional field
or a new plugin doesn't: older peers ignore what they don't know. Behaviour that only newer
apps support is announced with a capability ([Capabilities](capabilities.md)) instead.
