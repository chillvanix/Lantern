#!/bin/bash
# PostToolUse (Bash): after a commit that changed or removed an existing protocol fixture
# without touching LanternService.protocolVersion, reminds Claude to decide on the version.
# A reminder, not a block: an optional field changes fixtures but needs no new version.
set -uo pipefail

input="$(cat)"
command="$(jq -r '.tool_input.command // ""' <<< "$input")"
git_commit='(^|[[:space:];&|(])git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+commit([[:space:]]|$)'
git_dash_c='git[[:space:]]+-C[[:space:]]+([^[:space:];&|]+)'
[[ "$command" =~ $git_commit ]] || exit 0

dir="$(jq -r '.cwd // empty' <<< "$input")"
if [[ "$command" =~ $git_dash_c ]]; then dir="${BASH_REMATCH[1]}"; fi
root="$(git -C "${dir:-$PWD}" rev-parse --show-toplevel 2>/dev/null)" || exit 0

changed_fixtures="$(git -C "$root" show --name-status --format= HEAD 2>/dev/null | grep -E '^[MD][[:space:]]+Tests/Fixtures/protocol/')" || exit 0
if git -C "$root" show --format= HEAD -- Sources/LanternKit/Transport/LanternService.swift | grep -qE '^[+-].*protocolVersion'; then
  exit 0
fi

jq -n --arg files "$(cut -f2 <<< "$changed_fixtures" | head -10)" '{
  hookSpecificOutput: {
    hookEventName: "PostToolUse",
    additionalContext: ("This commit changed existing protocol fixtures but not LanternService.protocolVersion:\n" + $files +
      "\nDecide explicitly: a change an older peer cannot decode (new enum case, new required field, changed type) needs a version bump; a new optional field does not. Say which it is to the user.")
  }
}'
