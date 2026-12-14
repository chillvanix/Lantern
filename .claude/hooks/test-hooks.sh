#!/bin/bash
# Tests for the hooks in this folder: each rule once where it must block and once where it must
# not, run against throwaway git repositories. `/verify` runs it; it needs only bash, git, jq and
# swiftlint.
#
#   .claude/hooks/test-hooks.sh
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(git -C "$HOOKS" rev-parse --show-toplevel)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASSED=0 FAILED=0

# A repository on `main` with one commit, optionally on another branch.
make_repo() {
  local dir="$TMP/$1" branch="${2:-main}"
  git init -q -b main "$dir"
  git -C "$dir" -c user.email=t@example.com -c user.name=T commit -q --allow-empty -m init
  [[ "$branch" == main ]] || git -C "$dir" switch -q -c "$branch"
  printf '%s' "$dir"
}

# expect <name> <exit code> <hook> <json>: runs the hook with the JSON on stdin.
expect() {
  local name="$1" want="$2" hook="$3" json="$4" got
  output="$(printf '%s' "$json" | "$HOOKS/$hook" 2>&1)"; got=$?
  if [[ "$got" == "$want" ]]; then
    PASSED=$((PASSED + 1))
  else
    FAILED=$((FAILED + 1))
    printf '✘ %s: exit %s, expected %s\n%s\n' "$name" "$got" "$want" "$(sed 's/^/    /' <<< "$output")"
  fi
}

bash_input() { jq -n --arg c "$1" --arg d "$2" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}'; }

# --- guard-git.sh: AI attribution ---
repo="$(make_repo plain feature/x)"
expect "co-author trailer" 2 guard-git.sh "$(bash_input $'git commit -m "Fix\n\nCo-Authored-By: Claude <noreply@anthropic.com>"' "$repo")"
expect "generated-with line in a PR" 2 guard-git.sh "$(bash_input 'gh pr create --title T --body "🤖 Generated with [Claude Code](https://claude.com)"' "$repo")"
printf 'Fix\n\nCo-authored-by: Claude Opus <noreply@anthropic.com>\n' > "$repo/msg.txt"
expect "co-author in a message file" 2 guard-git.sh "$(bash_input 'git commit -F msg.txt' "$repo")"
expect "a message that only mentions Claude Code" 0 guard-git.sh "$(bash_input 'git commit --allow-empty -m "Hooks for Claude Code"' "$repo")"

# --- guard-git.sh: push rules ---
expect "--force" 2 guard-git.sh "$(bash_input 'git push --force origin feature/x' "$repo")"
expect "-f" 2 guard-git.sh "$(bash_input 'git push -f' "$repo")"
expect "--force-with-lease" 2 guard-git.sh "$(bash_input 'git push --force-with-lease' "$repo")"
expect "+refspec" 2 guard-git.sh "$(bash_input 'git push origin +feature/x' "$repo")"
expect "-f elsewhere in the command" 0 guard-git.sh "$(bash_input 'rm -f build.log && git push origin feature/x' "$repo")"
expect "push to main" 2 guard-git.sh "$(bash_input 'git push origin main' "$repo")"
expect "push HEAD:main" 2 guard-git.sh "$(bash_input 'git push origin HEAD:main' "$repo")"
expect "branch with main in its name" 0 guard-git.sh "$(bash_input 'git push origin feature/main-menu' "$repo")"
expect "a tag" 0 guard-git.sh "$(bash_input 'git push origin v0.5.0' "$repo")"
expect "bare push from a feature branch" 0 guard-git.sh "$(bash_input 'git push' "$repo")"
on_main="$(make_repo on-main)"
expect "bare push from main" 2 guard-git.sh "$(bash_input 'git push -u origin' "$on_main")"
expect "git -C into main" 2 guard-git.sh "$(bash_input "git -C $on_main push" "$repo")"
expect "unrelated command" 0 guard-git.sh "$(bash_input 'ls -la' "$repo")"

# --- guard-git.sh: lint before a commit ---
cp "$ROOT/.swiftlint.yml" "$repo/" && mkdir -p "$repo/Sources"
printf 'let x = 1    \n' > "$repo/Sources/Bad.swift"
git -C "$repo" add Sources/Bad.swift
expect "commit with a lint violation" 2 guard-git.sh "$(bash_input 'git commit -m "Add Bad"' "$repo")"
grep -q 'trailing_whitespace' <<< "$output" || { FAILED=$((FAILED + 1)); echo "✘ commit lint: the violation isn't named"; }

# --- lint-swift.sh ---
edit_input() { jq -n --arg f "$1" '{tool_name: "Edit", tool_input: {file_path: $f}}'; }
expect "lint an edited Swift file" 2 lint-swift.sh "$(edit_input "$repo/Sources/Bad.swift")"
grep -q '^Sources/Bad.swift:1:' <<< "$output" || { FAILED=$((FAILED + 1)); echo "✘ lint: violations not reported by repository-relative path"; }
expect "skip a non-Swift file" 0 lint-swift.sh "$(edit_input "$repo/msg.txt")"

# --- protocol-version-reminder.sh ---
proto="$(make_repo proto feature/p)"
mkdir -p "$proto/Tests/Fixtures/protocol" "$proto/Sources/LanternKit/Transport"
echo '{}' > "$proto/Tests/Fixtures/protocol/app.json"
echo 'public static let protocolVersion = 2' > "$proto/Sources/LanternKit/Transport/LanternService.swift"
git -C "$proto" add -A && git -C "$proto" -c user.email=t@example.com -c user.name=T commit -qm add
echo '{"a":1}' > "$proto/Tests/Fixtures/protocol/app.json"
git -C "$proto" -c user.email=t@example.com -c user.name=T commit -qam change
expect "fixture changed, version not" 0 protocol-version-reminder.sh "$(bash_input 'git commit -am change' "$proto")"
grep -q additionalContext <<< "$output" || { FAILED=$((FAILED + 1)); echo "✘ reminder: no additionalContext"; }
echo 'public static let protocolVersion = 3' > "$proto/Sources/LanternKit/Transport/LanternService.swift"
echo '{"a":2}' > "$proto/Tests/Fixtures/protocol/app.json"
git -C "$proto" -c user.email=t@example.com -c user.name=T commit -qam bump
expect "fixture and version changed" 0 protocol-version-reminder.sh "$(bash_input 'git commit -am bump' "$proto")"
[[ -z "$output" ]] || { FAILED=$((FAILED + 1)); echo "✘ reminder fired despite a version bump"; }

# --- build-on-stop.sh ---
expect "stop hook already active" 0 build-on-stop.sh '{"stop_hook_active": true}'
CLAUDE_PROJECT_DIR="$repo" expect "not a Swift package" 0 build-on-stop.sh '{"stop_hook_active": false}'
[[ -z "$output" ]] || { FAILED=$((FAILED + 1)); echo "✘ stop: blocked outside a Swift package"; }
package="$(make_repo package feature/b)"
mkdir -p "$package/Sources/Broken"
printf '// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: "Broken", targets: [.target(name: "Broken")])\n' > "$package/Package.swift"
printf 'let broken: Int = "text"\n' > "$package/Sources/Broken/Broken.swift"
CLAUDE_PROJECT_DIR="$package" expect "package that doesn't compile" 0 build-on-stop.sh '{"stop_hook_active": false}'
jq -e '.decision == "block" and (.reason | test("Broken.swift:1:.*error"))' <<< "$output" > /dev/null \
  || { FAILED=$((FAILED + 1)); echo "✘ stop: a compile error didn't block, or wasn't named"; }
printf 'let fine = 1\n' > "$package/Sources/Broken/Broken.swift"
CLAUDE_PROJECT_DIR="$package" expect "package that compiles" 0 build-on-stop.sh '{"stop_hook_active": false}'
[[ -z "$output" ]] || { FAILED=$((FAILED + 1)); echo "✘ stop: blocked a package that compiles"; }

printf '%s passed, %s failed\n' "$PASSED" "$FAILED"
(( FAILED == 0 ))
