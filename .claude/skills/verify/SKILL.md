---
name: verify
description: Run locally what CI runs for Lantern (SwiftLint, swift test, XcodeGen, the Mac app and both iOS demo builds) and report one line per step. Use before saying a change is done, before committing or opening a PR, and after merging or rebasing a branch.
argument-hint: "[--quick]"
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/verify.sh *) Bash(${CLAUDE_SKILL_DIR}/verify.sh)
---

# Verify

```sh
"${CLAUDE_SKILL_DIR}"/verify.sh            # all of .github/workflows/ci.yml, 2–6 min
"${CLAUDE_SKILL_DIR}"/verify.sh --quick    # lint and tests only, ~1 min
```

- `--quick` while iterating on `Sources/` or `Tests/`; the full run before a commit that touches
  `Apps/`, before a PR, and when asked.
- A failed step prints its errors; the full log is `.build/verify/<step>.log`.
- Failure caused by the current change: fix, re-run. Failure that also happens on the base branch:
  report it, don't fix it on the side. Missing tool: name it and its install command.
- Report the step lines as printed; name skipped steps as skipped.
