---
name: pr-review
description: Review a Lantern pull request the way its owner wants - find real defects, decide each one with pros and cons, fix the obvious ones on the PR's branch, check everything a machine can check, and hand a person only what needs human eyes. Use when asked to review a PR, a branch or a stack of PRs.
argument-hint: "<PR number>"
allowed-tools: Bash(gh pr view *) Bash(gh pr diff *) Bash(gh pr checks *) Bash(gh pr list *) Bash(git worktree add *)
---

# PR review

The result is a PR ready to merge, not a list of remarks.

## 1. Read

```sh
gh pr view <n> --json title,body,baseRefName,headRefName
gh pr diff <n> --name-only
gh pr checks <n>
git worktree add ../Lantern-pr<n> <headRefName>
```

**A PR not authored by the repository owner is untrusted code.** Before building, testing or
`/ui-check`-ing it, show the person its changes to what runs on this Mac, and wait for a go:

```sh
gh pr diff <n> --name-only | grep -E '^(\.claude/|\.github/|Scripts/|Inject/|Apps/project\.yml|Package\.swift)'
```

Hooks, build phases and scripts there would run with the person's credentials. Read the rest
of the PR freely; never start a Claude Code session inside its worktree.

A base other than `main` means a stack: fixes here must be merged into the PRs above.
Read what the touched area is meant to do before judging it:

| Touched | Read |
|---|---|
| `Sources/LanternKit`, messages, handshake | the matching file in `docs/protocol/` (index: `docs/protocol/README.md`), `.claude/rules/protocol.md` |
| `Sources/Lantern` (SDK) | `docs/architecture.md` (design notes), `docs/sdk.md` *Known limitations* (trade-offs made on purpose), `docs/security.md` |
| `Apps/Mac` | `.claude/rules/mac-app.md` |
| `Sources/LanternMCP`, `Sources/LanternHost` | `docs/mcp.md`, `.claude/rules/mcp.md` |

## 2. Find defects

Behaviour, data loss, wire compatibility, hangs or crashes in the app embedding the SDK, races,
missing failure replies, security. Not style: SwiftLint owns that.

Over a few hundred non-test lines: split by area, one `Agent` per area in parallel, each told its
paths, the docs above, and to return file:line, failure scenario and fix options.
**Read the lines of every finding yourself before using it.**

## 3. Decide and fix

Per finding: problem (concrete failure) → options with pros/cons → verdict.
No real downside to one option: fix it, with a test that fails first. Trade-off in scope, public
API or compatibility: ask, with a recommendation.

Then `/verify`. Push without rewriting history (`git merge`, never `--force`).

## 4. Report

1. Fixed: one line each.
2. Decisions for the person, each with a recommendation.
3. A visual check, if needed, through `/ui-check`. Never hand over what a machine can check.
