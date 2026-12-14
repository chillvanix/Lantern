---
paths:
  - "Sources/LanternMCP/**"
  - "Sources/LanternHost/**"
  - "Sources/lantern-mcp/**"
  - "Apps/Mac/MCP/**"
---

# MCP: tools for agents

`docs/mcp.md` is the contract: every Lantern host offers the same tools, whatever platform the
inspected app runs on.

- Keep tool names, arguments, result keys and annotations (read-only, destructive, idempotent) in step with
  `docs/mcp.md`; a change to one is a change to the other, in the same commit.
- Results are compact JSON for a model to read. Lists and bodies have caps, stated in the doc and
  in the result (`truncated`, totals), so one call can't flood the agent's context.
- The tools see the app only through `LanternInspector` / `InspectedSession`. Logic worth a test
  goes into `LanternMCP` or `LanternHost`, where `swift test` covers it, not into the Mac app.
- The transport is a Unix socket only the user can open. Never a network port.
