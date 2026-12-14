#!/bin/bash
# Runs locally what CI runs (.github/workflows/ci.yml) and prints one line per step.
#
#   .claude/skills/verify/verify.sh           # lint, tests, project, all three app builds
#   .claude/skills/verify/verify.sh --quick   # lint and tests only
#
# Logs go to .build/verify/<step>.log; a failed step prints the lines that explain it.
# Exit status: 0 when every step passed, 1 otherwise.
set -uo pipefail

ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
LOGS="$ROOT/.build/verify"
QUICK=0
[[ "${1:-}" == "--quick" ]] && QUICK=1
mkdir -p "$LOGS"
cd "$ROOT" || exit 1

FAILED=0
# step <name> <command…>: runs the command with its output in a log, then reports.
step() {
  local name="$1"; shift
  local log="$LOGS/$name.log" start=$SECONDS
  if "$@" > "$log" 2>&1; then
    printf '✅ %-22s %4ss\n' "$name" $((SECONDS - start))
  else
    FAILED=1
    printf '❌ %-22s %4ss   log: %s\n' "$name" $((SECONDS - start)) "${log#"$ROOT"/}"
    # The compiler's, linter's and tests' own words (file:line: error, failed expectations),
    # without colour codes, compiler command lines or repeats.
    sed -E $'s/\x1b\\[[0-9;]*m//g' "$log" \
      | grep -E '^/.*:[0-9]+(:[0-9]+)?: (error|warning):|✘ Test|Fatal error|error: no such|command not found' \
      | sed "s|$ROOT/||" | awk '!seen[$0]++' | head -20 | cut -c1-300 | sed 's/^/     /'
  fi
}

build() {
  local scheme="$1" destination="$2"
  xcodebuild build -project Apps/Lantern.xcodeproj -scheme "$scheme" -destination "$destination" \
    -derivedDataPath .build/verify/DerivedData CODE_SIGNING_ALLOWED=NO -quiet
}

step swiftlint swiftlint lint --strict --quiet
step "hook tests" .claude/hooks/test-hooks.sh
step "swift test" swift test --parallel
if [[ $QUICK == 0 ]]; then
  step xcodegen bash -c 'cd Apps && xcodegen generate --quiet'
  step LanternMac build LanternMac 'generic/platform=macOS'
  step LanternDemo build LanternDemo 'generic/platform=iOS Simulator'
  step LanternDemoNoSDK build LanternDemoNoSDK 'generic/platform=iOS Simulator'
fi

exit $FAILED
