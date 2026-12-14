---
name: ui-check
description: Prepare a visual check of a Lantern UI change for a person - build the right branch, launch Lantern for Mac and the Brew demo in a Simulator - and hand over one or two short steps with the expected result. Use when a change affects what the Mac app or the demo shows and only human eyes can confirm it.
argument-hint: "[--branch <name>] [--app sdk|nosdk|demo]"
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/prepare.sh *) Bash(${CLAUDE_SKILL_DIR}/prepare.sh) Bash(xcrun simctl io * screenshot *)
---

# UI check

Only after `/verify` passes.

## 1. Prepare

```sh
"${CLAUDE_SKILL_DIR}"/prepare.sh [--branch <name>] [--app sdk|nosdk|demo]
```

| `--app` | When |
|---|---|
| `sdk` (default) | Most changes: Brew with the SDK in a Simulator |
| `nosdk` | The SDK-free path (`Inject/`): Brew without the SDK, Lantern's library inserted |
| `demo` | Mac-app-only UI the demo device shows; no Simulator, fastest |

A failed build stops here: fix it before asking anyone to look.

## 2. Look yourself first

`xcrun simctl io <Simulator id> screenshot <scratchpad>/ui.png`, then read the image. Use the id
the script printed, not `booted`: with several Simulators running, `booted` picks any of them. If it answers the
question, report and stop.

## 3. Hand over

At most two steps, each one or two sentences plus **Expected:**. Say which branch is running.

- Copy labels from the UI strings in code (`Text("…")`, `Label("…")`, `title`), not from type or
  case names: `.integer` shows as "Int".
- Say what must *not* appear when a regression is the point.

When the person reports back, compare with the expected result and say plainly whether it matches.
