# The defaults channel

[← The Lantern wire protocol](../README.md)

User defaults. A **suite** is one store: absent (`nil`) means `UserDefaults.standard`, and
`"<name>"` means `UserDefaults(suiteName:)`, App Group suites among them.

| Direction | Message | JSON |
|---|---|---|
| host | `fetch(suite?)` | `{"fetch":{}}` · `{"fetch":{"suite":"group.coffee.brew"}}` |
| host | `set(key, value, suite?)` | `{"set":{"key":"discount","value":{"type":"double","value":0.15}}}` |
| host | `remove(key, suite?)` | `{"remove":{"key":"theme","suite":"group.coffee.brew"}}` |
| device | `snapshot(DefaultsSnapshot)` | `{"snapshot":{"_0":{"suite":"…","entries":[{"key":"…","value":{…}}],"availableSuites":["…"]}}}` |

- **On connect:** `snapshot` of the standard suite.
- **`fetch`** answers the requesting host with a snapshot of that suite, and from then on the app
  *watches* the suite: every change to it sends a fresh snapshot to every host.
- **`set` / `remove`** change one key. The resulting snapshot is the confirmation; there is no
  other reply (`UserDefaults` writes don't fail).
- **`snapshot`** is the whole suite, not a diff. `entries` are the app's own keys only (no
  global or registration domain), sorted by key. `availableSuites` lists every suite a host can
  fetch besides the standard one, sorted. Changes are coalesced: one snapshot at most every
  200 ms per suite.
