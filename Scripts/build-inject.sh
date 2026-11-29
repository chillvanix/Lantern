#!/bin/bash
# Builds libLanternInject.dylib (Inject/) for the iOS Simulator.
#
#   Scripts/build-inject.sh <output.dylib> [scratch-dir] [arch…]
#
# Default architectures: arm64 and x86_64 (Intel Macs, Rosetta Simulators), merged with lipo.
# Lantern.app's build runs this as a script phase (Apps/project.yml) and signs the result.
set -euo pipefail

OUTPUT="$1"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRATCH="${2:-$ROOT/Inject/.build}"
shift $(( $# > 1 ? 2 : 1 ))
ARCHS=("$@")
[ ${#ARCHS[@]} -eq 0 ] && ARCHS=(arm64 x86_64)

# Called from Xcode, the environment describes the macOS app being built (SDKROOT, deployment
# targets, compiler flags); swift build must not inherit any of it.
DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
clean() { env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$HOME" DEVELOPER_DIR="$DEVELOPER_DIR" "$@"; }

SDK="$(clean xcrun --sdk iphonesimulator --show-sdk-path)"
SLICES=()
for ARCH in "${ARCHS[@]}"; do
  ARGS=(--package-path "$ROOT/Inject" --scratch-path "$SCRATCH/$ARCH" -c release --triple "$ARCH-apple-ios18.0-simulator" --sdk "$SDK")
  clean xcrun swift build "${ARGS[@]}" >&2
  # Where products land differs between SwiftPM versions (and build systems); ask it.
  SLICE="$(clean xcrun swift build "${ARGS[@]}" --show-bin-path)/libLanternInject.dylib"
  [ -f "$SLICE" ] || { echo "error: no libLanternInject.dylib at $SLICE" >&2; exit 1; }
  SLICES+=("$SLICE")
done

# Replace, never overwrite in place: the kernel caches code signatures per file, and a
# rewritten signed binary gets its loader killed ("Code Signature Invalid").
mkdir -p "$(dirname "$OUTPUT")"
TMP="$OUTPUT.tmp.$$"
if [ ${#SLICES[@]} -eq 1 ]; then cp "${SLICES[0]}" "$TMP"; else clean xcrun lipo -create "${SLICES[@]}" -output "$TMP"; fi
mv -f "$TMP" "$OUTPUT"
echo "$OUTPUT"
