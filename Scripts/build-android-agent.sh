#!/bin/bash
# Builds lantern-agent.apk, Lantern's agent for Android apps built without the SDK
# (docs/android-no-sdk.md), and copies it to <output.apk>.
#
#   Scripts/build-android-agent.sh <output.apk> [--optional]
#
# Needs a JDK (17 or newer) and the Android SDK; Gradle installs the NDK and CMake the agent
# pins. Lantern.app's build runs this as a script phase (Apps/project.yml):
#
# - Release builds require the agent: a Lantern without it can't inspect Android apps
#   built without the SDK.
# - Debug builds pass --optional: without a JDK or the Android SDK (someone working only on
#   the iOS side), the build warns and goes on, and the app says the agent is missing.
#   LANTERN_SKIP_ANDROID_AGENT=1 skips it on purpose (CI's macOS job, whose Android jobs
#   build and test the agent already).
set -euo pipefail

OUTPUT="${1:?usage: Scripts/build-android-agent.sh <output.apk> [--optional]}"
OPTIONAL=0
[ "${2:-}" = "--optional" ] && OPTIONAL=1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

skip() {
  if [ "$OPTIONAL" = 1 ]; then
    echo "warning: $1 This build of Lantern can't start Lantern in Android apps built without the SDK." >&2
    rm -f "$OUTPUT"
    exit 0
  fi
  echo "error: $1" >&2
  exit 1
}

if [ "$OPTIONAL" = 1 ] && [ "${LANTERN_SKIP_ANDROID_AGENT:-0}" = 1 ]; then
  rm -f "$OUTPUT"
  echo "note: LANTERN_SKIP_ANDROID_AGENT=1, the Android agent isn't built." >&2
  exit 0
fi

# Xcode doesn't pass on the shell's environment, so look where JDKs and the SDK usually are.
first_directory() {
  for candidate in "$@"; do
    if [ -n "$candidate" ] && [ -d "$candidate" ]; then echo "$candidate"; return; fi
  done
}
JDK="$(first_directory \
  "${JAVA_HOME:-}" \
  "$(/usr/libexec/java_home -v 17+ 2>/dev/null || true)" \
  /opt/homebrew/opt/openjdk@21 /opt/homebrew/opt/openjdk \
  "/Applications/Android Studio.app/Contents/jbr/Contents/Home")"
SDK="$(first_directory "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk")"
[ -n "$JDK" ] || skip "No JDK found (set JAVA_HOME, or install JDK 21)."
[ -n "$SDK" ] || skip "No Android SDK found (set ANDROID_HOME, or install Android Studio)."

# Called from Xcode, the environment describes the macOS app being built (SDKROOT, compiler
# flags, deployment targets), which the NDK's CMake build must not inherit.
env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$HOME" JAVA_HOME="$JDK" ANDROID_HOME="$SDK" ANDROID_SDK_ROOT="$SDK" \
  "$ROOT/android/gradlew" -p "$ROOT/android" --quiet --console=plain :agent:agentBundle >&2

BUILT="$ROOT/android/agent/build/agent/lantern-agent.apk"
[ -f "$BUILT" ] || { echo "error: Gradle built no agent bundle at $BUILT" >&2; exit 1; }
mkdir -p "$(dirname "$OUTPUT")"
cp "$BUILT" "$OUTPUT.tmp.$$"
mv -f "$OUTPUT.tmp.$$" "$OUTPUT"
echo "$OUTPUT"
