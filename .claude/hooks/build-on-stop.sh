#!/bin/bash
# Stop: Claude doesn't finish a turn with package code that doesn't compile. Runs only when
# Swift files in the package changed; the apps are left to /verify (a build takes minutes).
set -uo pipefail

input="$(cat)"
# Already continuing because of this hook: let it stop rather than loop.
[[ "$(jq -r '.stop_hook_active // false' <<< "$input")" == true ]] && exit 0

root="${CLAUDE_PROJECT_DIR:-$PWD}"
[[ -f "$root/Package.swift" ]] || exit 0
git -C "$root" status --porcelain --untracked-files=all -- Sources Tests Package.swift 2>/dev/null | grep -qE '\.swift$' || exit 0

if ! output="$(cd "$root" && swift build --build-tests 2>&1)"; then
  errors="$(sed -E $'s/\x1b\\[[0-9;]*m//g' <<< "$output" | grep -E '^/.*: error:' | sed "s|$root/||" | awk '!seen[$0]++' | head -15)"
  # No file:line errors (a manifest or dependency problem): show the end of the output instead.
  [[ -n "$errors" ]] || errors="$(tail -15 <<< "$output")"
  jq -n --arg errors "$errors" '{decision: "block", reason: ("The package no longer compiles. Fix it before finishing:\n" + $errors)}'
fi
exit 0
