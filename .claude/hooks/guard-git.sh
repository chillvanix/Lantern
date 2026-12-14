#!/bin/bash
# PreToolUse (Bash): the project's git rules, enforced rather than asked for.
#
#   1. No AI attribution in commit messages or PR descriptions.
#   2. No push to main and no force push: main only changes through PRs.
#   3. A commit with Swift changes passes SwiftLint; one that touches the protocol also passes
#      the protocol fixture tests (which fail if a message's wire shape changed unnoticed).
#
# Exit 2 blocks the command; what is printed on stderr is shown to Claude as the reason.
set -uo pipefail

input="$(cat)"
command="$(jq -r '.tool_input.command // ""' <<< "$input")"
cwd="$(jq -r '.cwd // empty' <<< "$input")"

block() { printf '%s\n' "$@" >&2; exit 2; }

# Regular expressions live in variables: inside [[ =~ ]], bash would read ; & | as syntax.
sep='(^|[[:space:];&|(])'
git_word="${sep}git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+"
git_dash_c='git[[:space:]]+-C[[:space:]]+([^[:space:];&|]+)'
leading_cd='^[[:space:]]*cd[[:space:]]+([^;&|]*[^;&|[:space:]])[[:space:]]*&&'
gh_pr_write="${sep}gh[[:space:]]+pr[[:space:]]+(create|edit)([[:space:]]|$)"
message_file='(-F|--file|--body-file)[[:space:]=]+([^[:space:];&|]+)'
push_args="${git_word}push([^;&|]*)"
force_flag='[[:space:]](--force|--force-with-lease|--force-if-includes|-f|--mirror)([[:space:]=])'
plus_refspec='[[:space:]][+][A-Za-z0-9_/.:-]+'
main_refspec='[[:space:]:/](main|refs/heads/main)[[:space:]]'
no_refspec='^([[:space:]]+(-u|--set-upstream|origin|-q|--quiet))*[[:space:]]*$'
commit_all='[[:space:]](-a|--all|-[A-Za-z]*a[A-Za-z]*)([[:space:]]|$)'

# The directory git will run in: `git -C <dir>`, a leading `cd <dir> &&`, or the session's cwd.
repo_dir() {
  local dir="${cwd:-$PWD}"
  if [[ "$command" =~ $git_dash_c ]]; then
    dir="${BASH_REMATCH[1]}"
  elif [[ "$command" =~ $leading_cd ]]; then
    dir="${BASH_REMATCH[1]}"
  fi
  dir="${dir/#\~/$HOME}"
  [[ "$dir" = /* ]] || dir="${cwd:-$PWD}/$dir"
  printf '%s' "$dir"
}

is_commit=0 is_push=0 is_pr=0
[[ "$command" =~ ${git_word}commit([[:space:]]|$) ]] && is_commit=1
[[ "$command" =~ ${git_word}push([[:space:]]|$) ]] && is_push=1
[[ "$command" =~ $gh_pr_write ]] && is_pr=1
(( is_commit || is_push || is_pr )) || exit 0

# --- 1. AI attribution ---------------------------------------------------------------------
if (( is_commit || is_pr )); then
  text="$command"
  # Messages and bodies passed as files: -F/--file (git), --body-file (gh).
  if [[ "$command" =~ $message_file ]]; then
    file="${BASH_REMATCH[2]}"
    [[ "$file" = /* ]] || file="$(repo_dir)/$file"
    [[ -f "$file" ]] && text+=$'\n'"$(cat "$file")"
  fi
  if grep -qiE 'co-authored-by:.*(claude|anthropic)|generated (with|by) \[?claude|🤖 generated' <<< "$text"; then
    block "Blocked: the message credits an AI tool (Co-Authored-By: Claude, \"Generated with Claude Code\" or similar)." \
          "This project's commits and PRs describe only the change. Remove that line and run the command again."
  fi
fi

# --- 2. Push rules -------------------------------------------------------------------------
if (( is_push )); then
  # Only the push's own arguments, so `rm -f x && git push` isn't read as a force push.
  args=" "
  [[ "$command" =~ $push_args ]] && args="${BASH_REMATCH[3]} "
  if [[ "$args" =~ $force_flag ]] || [[ "$args" =~ $plus_refspec ]]; then
    block "Blocked: force push rewrites published history." \
          "Integrate with \`git merge\` (or rebase only commits that were never pushed) and push normally."
  fi
  if [[ "$args" =~ $main_refspec ]]; then
    block "Blocked: main only changes through pull requests. Push a branch and open a PR."
  fi
  # A push without a refspec pushes the current branch; from main, that's main.
  if [[ "$args" =~ $no_refspec ]]; then
    branch="$(git -C "$(repo_dir)" rev-parse --abbrev-ref HEAD 2>/dev/null)"
    [[ "$branch" == main ]] && block "Blocked: this pushes main, which only changes through pull requests. Push a branch and open a PR."
  fi
fi

# --- 3. Checks before a commit -------------------------------------------------------------
if (( is_commit )); then
  dir="$(repo_dir)"
  root="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || exit 0
  # What the commit will contain: the index, plus tracked changes when -a/--all is given.
  if [[ "$command" =~ $commit_all ]]; then
    changed="$(git -C "$root" diff HEAD --name-only 2>/dev/null)"
  else
    changed="$(git -C "$root" diff --cached --name-only 2>/dev/null)"
  fi

  if grep -qE '\.swift$|^\.swiftlint\.yml$' <<< "$changed"; then
    if ! lint="$(cd "$root" && swiftlint lint --strict --quiet 2>&1)"; then
      block "Blocked: SwiftLint reports violations. Fix them, then commit again:" "$(sed "s|$root/||" <<< "$lint" | head -20)"
    fi
  fi

  if grep -qE '^(Sources/LanternKit/|Tests/LanternKitTests/Protocol/|Tests/Fixtures/protocol/)' <<< "$changed"; then
    if ! tests="$(cd "$root" && swift test --filter ProtocolFixture 2>&1)"; then
      block "Blocked: the protocol fixture tests fail, so a message's wire shape no longer matches its golden fixture." \
            "If the change to the wire is deliberate, re-record (LANTERN_RECORD_FIXTURES=1 swift test --filter ProtocolFixture) and review the diff." \
            "$(sed -E $'s/\x1b\\[[0-9;]*m//g' <<< "$tests" | grep -E '✘|error:' | head -15)"
    fi
  fi
fi

exit 0
