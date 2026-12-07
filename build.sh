#!/bin/bash
# Builds MoireDesk.app with swiftc only: the Command Line Tools are enough, no Xcode.
#
#   ./build.sh              build build/MoireDesk.app (one app for Intel and Apple Silicon Macs)
#   ./build.sh install      build, then install it in ~/Applications and start it
#   ./build.sh uninstall    quit it, then delete ~/Applications/MoireDesk.app and its settings
#   ./build.sh test         build and run moiretest: checks the GPU code on every GPU of this
#                           Mac, times it, and saves pictures and report.txt to build/test-out
#   ./build.sh dist         build, then zip it to build/MoireDesk.zip (for a GitHub release)
#   ./build.sh demo         render the frames of the README animation to build/demo-frames
#                           (then: python3 tools/make_demo.py, which needs Pillow and ffmpeg)
set -euo pipefail
cd "$(dirname "$0")"

OUT="$PWD/build"
APP="$OUT/MoireDesk.app"
DEST="$HOME/Applications/MoireDesk.app"
BUNDLE_ID="io.github.alyssa-adams.moiredesk"
MODCACHE="${TMPDIR:-/tmp}/moiredesk-swift-module-cache"
MIN_MACOS=14.0
mkdir -p "$OUT"

swiftc_for() {   # swiftc_for <arch> <swiftc arguments...>
  local arch=$1; shift
  swiftc -swift-version 5 -O -parse-as-library -target "$arch-apple-macos$MIN_MACOS" \
    -module-cache-path "$MODCACHE" "$@"
}

build() {
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp Sources/Info.plist "$APP/Contents/Info.plist"
  local parts=()
  for arch in x86_64 arm64; do
    swiftc_for "$arch" -module-name MoireDesk -o "$OUT/MoireDesk-$arch" Sources/*.swift \
      -framework AppKit -framework Metal -framework QuartzCore -framework CoreGraphics \
      -framework ServiceManagement
    parts+=("$OUT/MoireDesk-$arch")
  done
  lipo -create -output "$APP/Contents/MacOS/MoireDesk" "${parts[@]}"
  rm -f "${parts[@]}"
  codesign --force --sign - "$APP"     # ad-hoc signature: enough to run, not notarized
  echo "built $APP ($(lipo -archs "$APP/Contents/MacOS/MoireDesk"))"
}

quit_running() {
  killall MoireDesk 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -xq MoireDesk || return 0; sleep 0.3; done
}

case "${1:-build}" in
  build) build ;;
  install)
    build
    quit_running
    # Delete the old copy first, never copy over it: macOS caches a running program's code
    # signature, and an app rewritten in place no longer matches it, so macOS kills it at launch.
    rm -rf "$DEST"
    mkdir -p "$HOME/Applications"
    ditto "$APP" "$DEST"
    open "$DEST"
    echo "installed $DEST: look for the hexagon icon in the menu bar" ;;
  uninstall)
    quit_running
    rm -rf "$DEST"
    defaults delete "$BUNDLE_ID" 2>/dev/null || true
    echo "removed $DEST and its settings. If Start at Login was on, also remove MoireDesk in"
    echo "System Settings → General → Login Items & Extensions." ;;
  test)
    arch=$(uname -m)
    swiftc_for "$arch" -module-name moiretest -o "$OUT/moiretest" tools/moiretest.swift \
      Sources/MoireSettings.swift Sources/MoireShaders.swift Sources/MoireGPU.swift \
      -framework AppKit -framework Metal -framework CoreGraphics -framework ImageIO \
      -framework UniformTypeIdentifiers
    codesign --force --sign - "$OUT/moiretest"
    "$OUT/moiretest" "$OUT/test-out" ;;
  demo)
    arch=$(uname -m)
    swiftc_for "$arch" -module-name demo -o "$OUT/demo" tools/demo.swift \
      Sources/MoireSettings.swift Sources/MoireShaders.swift Sources/MoireGPU.swift \
      -framework AppKit -framework Metal -framework CoreGraphics -framework ImageIO \
      -framework UniformTypeIdentifiers
    codesign --force --sign - "$OUT/demo"
    "$OUT/demo" "$OUT/demo-frames" ;;
  dist)
    build
    rm -f "$OUT/MoireDesk.zip"
    ditto -c -k --keepParent --norsrc --noextattr --noacl "$APP" "$OUT/MoireDesk.zip"
    echo "packed $OUT/MoireDesk.zip" ;;
  *) echo "usage: ./build.sh [build | install | uninstall | test | dist | demo]" >&2; exit 1 ;;
esac
