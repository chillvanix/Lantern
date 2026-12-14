---
name: release
description: Publish a new version of Lantern - pick the version, bump it through a PR, tag, watch the release workflow, and check that the signed DMG, the GitHub release and the Homebrew cask all came out right. Only when the user asks for a release.
argument-hint: "[version, e.g. 0.5.0]"
disable-model-invocation: true
allowed-tools: Bash(gh run list *) Bash(gh run view *) Bash(gh run watch *) Bash(gh release view *) Bash(gh pr list *) Bash(git log *) Bash(git fetch *)
---

# Release

How releases are built and published: `RELEASING.md` and `.github/workflows/release.yml`. Read
both first; this skill only adds the checks around them. **(confirm)** = ask before doing it.

## 1. Preconditions

```sh
git fetch --tags origin
gh run list --branch main --workflow CI --limit 1     # must be green
gh pr list                                            # ask about any meant for this release
```

## 2. Version

`git log --first-parent --oneline $(git describe --tags --abbrev=0 origin/main)..origin/main`

| Since the last tag | Bump (below 1.0) |
|---|---|
| `LanternService.protocolVersion` changed, or public SDK API removed/changed | minor |
| New features | minor |
| Fixes only | patch |

Propose it with the reason in one line.

## 3. Bump PR

Branch `release/<version>`: set `sdkVersion` in `Sources/LanternKit/Transport/LanternService.swift`
and the version in the README's `.package(url:…, from:)` line. `/verify`, open the PR, wait for
the merge and a green CI on `main`.

## 4. Tag (confirm)

Show version, commit and changes. On a yes:

```sh
git tag -a v<version> -m "Lantern <version>" origin/main && git push origin v<version>
gh run watch "$(gh run list --workflow Release --limit 1 --json databaseId --jq '.[0].databaseId')" --exit-status
```

Failure: `gh run view <id> --log-failed`, report, stop. Never move or delete a pushed tag without asking.

## 5. Check the result

| Check | Command | Expected |
|---|---|---|
| Assets | `gh release view v<version>` | `Lantern-<version>.dmg` and `.sha256` |
| Signed, notarized | `spctl --assess --type open --context context:primary-signature -v <dmg>`; `xcrun stapler validate <dmg>` | accepted; validated. Unsigned = problem to report |
| Checksum | `shasum -a 256 <dmg>` | equals the `.sha256` |
| Cask | `gh api repos/chillvanix/homebrew-tap/contents/Casks/lantern.rb --jq .content \| base64 -d` | new `version`, same `sha256` |

Download the DMG into the scratchpad. Report one line per check and the release URL.

## 6. Notes (confirm)

Offer short user-facing notes (new, what to update, known issues) for `gh release edit v<version> --notes-file …`.
