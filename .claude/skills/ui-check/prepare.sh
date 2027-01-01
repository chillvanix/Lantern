#!/bin/bash
# Builds Lantern for Mac and the Brew demo from a branch and leaves both running, so a person
# only has to look.
#
#   .claude/skills/ui-check/prepare.sh [--branch <name>] [--app sdk|nosdk|demo]
#
#   --branch   build this branch in its own worktree (.claude/worktrees/ui-<name>);
#              default: the current checkout, uncommitted changes included
#   --app      sdk    Brew with the SDK in a Simulator (default)
#              nosdk  Brew without the SDK, launched with Lantern's library inserted
#              demo   no Simulator: the Mac app's built-in demo device (-demo)
set -euo pipefail

BRANCH="" APP=sdk
while [[ $# -gt 0 ]]; do
  case "$1" in
    --branch) BRANCH="$2"; shift 2 ;;
    --app) APP="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
SOURCE="$ROOT"
if [[ -n "$BRANCH" ]]; then
  SOURCE="$ROOT/.claude/worktrees/ui-${BRANCH//\//-}"
  git -C "$ROOT" fetch --quiet origin "$BRANCH" 2>/dev/null || true
  REF="$(git -C "$ROOT" rev-parse --verify --quiet "origin/$BRANCH" || git -C "$ROOT" rev-parse --verify "$BRANCH")"
  if [[ -d "$SOURCE" ]]; then
    git -C "$SOURCE" checkout --quiet --detach "$REF"
  else
    git -C "$ROOT" worktree add --quiet --detach "$SOURCE" "$REF"
  fi
fi
DERIVED="$SOURCE/.build/ui-check"
LOG="$DERIVED/build.log"
mkdir -p "$DERIVED"

say() { printf '▸ %s\n' "$*"; }
build() {
  xcodebuild build -project "$SOURCE/Apps/Lantern.xcodeproj" -scheme "$1" -destination "$2" \
    -derivedDataPath "$DERIVED" -quiet >> "$LOG" 2>&1 \
    || { echo "Build of $1 failed:"; grep -E ': error:' "$LOG" | sort -u | head -20; exit 1; }
}

say "Building from ${BRANCH:-$(git -C "$SOURCE" rev-parse --abbrev-ref HEAD)} @ $(git -C "$SOURCE" rev-parse --short HEAD)"
: > "$LOG"
(cd "$SOURCE/Apps" && xcodegen generate --quiet)
build LanternMac 'platform=macOS'
MAC_APP="$DERIVED/Build/Products/Debug/Lantern.app"

if [[ "$APP" != demo ]]; then
  SCHEME=LanternDemo BUNDLE=dev.lantern.demo PRODUCT=Brew
  [[ "$APP" == nosdk ]] && SCHEME=LanternDemoNoSDK BUNDLE=dev.lantern.demo.nosdk PRODUCT=BrewNoSDK
  build "$SCHEME" 'generic/platform=iOS Simulator'

  DEVICE="$(xcrun simctl list devices booted | grep -Eo '[0-9A-F-]{36}' | head -1 || true)"
  if [[ -z "$DEVICE" ]]; then
    DEVICE="$(xcrun simctl list devices available | grep -E 'iPhone' | grep -Eo '[0-9A-F-]{36}' | head -1)"
    say "Booting a Simulator"
    xcrun simctl boot "$DEVICE"
  fi
  # Show the Simulator's window where the app exists; a headless Simulator works just as well.
  open -g -b com.apple.iphonesimulator 2>/dev/null || true
  xcrun simctl install "$DEVICE" "$DERIVED/Build/Products/Debug-iphonesimulator/$PRODUCT.app"
fi

say "Starting Lantern for Mac"
# Only copies an earlier check left running: the person may have their own Lantern open.
pkill -f '/\.build/ui-check/Build/Products/Debug/Lantern\.app/Contents/MacOS/Lantern' 2>/dev/null && sleep 1 || true
if pgrep -x Lantern > /dev/null; then
  say "Another Lantern is open and was left alone; the copy to check is the window that opens now"
fi
if [[ "$APP" == demo ]]; then
  open -n "$MAC_APP" --args -demo
else
  open -n "$MAC_APP"
fi

if [[ "$APP" != demo ]]; then
  xcrun simctl terminate "$DEVICE" "$BUNDLE" 2>/dev/null || true
  if [[ "$APP" == nosdk ]]; then
    # Lantern unpacks its Simulator library at launch; wait for it, then insert it.
    LIBRARY="$HOME/Library/Application Support/Lantern/libLanternInject.dylib"
    for _ in $(seq 20); do [[ -f "$LIBRARY" ]] && break; sleep 0.5; done
    SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="$LIBRARY" xcrun simctl launch "$DEVICE" "$BUNDLE" > /dev/null
  else
    xcrun simctl launch "$DEVICE" "$BUNDLE" > /dev/null
  fi
  say "Ready: Lantern for Mac and $PRODUCT ($BUNDLE) on Simulator $DEVICE"
else
  say "Ready: Lantern for Mac with its demo device"
fi
