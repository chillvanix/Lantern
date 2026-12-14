#!/bin/bash
# PostToolUse (Edit|Write): lints a Swift file right after it was written, so violations are
# fixed while the change is fresh rather than at commit time.
# Exit 2 hands the violations to Claude; the edit itself has already happened.
set -uo pipefail

file="$(jq -r '.tool_input.file_path // empty')"
[[ "$file" == *.swift && -f "$file" ]] || exit 0
# Physical paths on both sides, so the repository prefix can be cut (/var is /private/var on macOS).
file="$(cd "$(dirname "$file")" && pwd -P)/$(basename "$file")"
root="$(git -C "$(dirname "$file")" rev-parse --show-toplevel 2>/dev/null)" || exit 0
[[ -f "$root/.swiftlint.yml" ]] || exit 0

# --force-exclude keeps the config's `excluded` paths excluded even when named explicitly.
if ! output="$(cd "$root" && swiftlint lint --strict --quiet --force-exclude "$file" 2>&1)"; then
  printf 'SwiftLint, %s:\n%s\n' "${file#"$root"/}" "$(sed "s|$root/||" <<< "$output")" >&2
  exit 2
fi
exit 0
