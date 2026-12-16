---
paths:
  - "Apps/Mac/**"
---

# The Mac app

- SwiftUI with Observation (`@Observable` models, no `ObservableObject`). Default `MainActor`
  isolation for the whole target.
- `Workspace` finds apps (loopback scan, usbmuxd) and owns one `Session` per connected app; each
  `Session` owns the per-plugin stores in `Model/` that the views read.
- Views stay thin. Filtering, validation and anything worth a test go into the model or, better,
  into `LanternHost` (Mac-model logic such as `MockStore`) or `LanternKit`, where `swift test`
  covers it. `Apps/MacUITests` drives the UI only, against an `-isolated` copy.
- Databases: `Session.databaseSource()` picks where they're read from (`DatabaseSources` in
  `LanternHost`): a Simulator app's container on this Mac's disk, else the app's SDK. The demo
  device writes real SQLite files to a temporary folder and is read the same way.
- `MCP/` serves the MCP tools. `MCPHost` owns the socket listener; `Workspace+Inspector.swift`
  conforms `Workspace` and `Session` to `LanternInspector` / `InspectedSession`, the seam the
  tools use. Keep it to translating names; behaviour belongs in the model.
- Look and spacing come from `Design/` (`Theme.swift`, `Badge`, `CodeBlock`, …); reuse them
  before adding new styles.
- After adding or removing files, run `xcodegen generate` in `Apps/`.
- Check UI changes in the running app. `-demo` shows a built-in demo device; for a real one, run
  `LanternDemo` in a Simulator next to the Mac app.
