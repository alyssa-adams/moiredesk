#!/bin/bash
# Builds MoireDesk.app with swiftc only: the Command Line Tools are enough, no Xcode.
#
#   ./build.sh              build build/MoireDesk.app (one app for Intel and Apple Silicon Macs)
#   ./build.sh install      install it in ~/Applications and start it
#   ./build.sh uninstall    quit it, then delete ~/Applications/MoireDesk.app, its settings, its
#                           log and its Screen Recording permission
#   ./build.sh test         build and run moiretest and melttest: they check the GPU code of the
#                           wallpaper and of the screensaver on every GPU of this Mac, time it,
#                           and save pictures and two reports to build/test-out
#   ./build.sh dist         zip it to build/MoireDesk.zip (for a GitHub release)
#   ./build.sh demo         render the frames of the wallpaper's README animation to
#                           build/demo-frames (then: python3 tools/make_demo.py, which needs
#                           Pillow and ffmpeg)
#   ./build.sh meltdemo     render the frames of the screensaver's README animation to
#                           build/melt-frames (then: tools/make_melt_gif.sh, which needs ffmpeg)
#
# install and dist build the app first, unless build/MoireDesk.app is already there and newer
# than everything it is made from. So the zip holds the very build that was installed and tried.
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
    echo "compiling for $arch (this can take a few minutes)..."
    swiftc_for "$arch" -module-name MoireDesk -o "$OUT/MoireDesk-$arch" Sources/*.swift \
      -framework AppKit -framework Metal -framework QuartzCore -framework CoreGraphics \
      -framework ServiceManagement -framework IOKit -framework SystemConfiguration
    parts+=("$OUT/MoireDesk-$arch")
  done
  lipo -create -output "$APP/Contents/MacOS/MoireDesk" "${parts[@]}"
  rm -f "${parts[@]}"
  codesign --force --sign - "$APP"     # ad-hoc signature: enough to run, not notarized
  echo "built $APP ($(lipo -archs "$APP/Contents/MacOS/MoireDesk"))"
}

# Is build/MoireDesk.app whole, and newer than everything it is made from?
up_to_date() {
  local bin="$APP/Contents/MacOS/MoireDesk"
  [ -x "$bin" ] || return 1
  [ -z "$(find Sources build.sh -newer "$bin" -print -quit)" ] || return 1
  [ "$(lipo -archs "$bin" 2>/dev/null)" = "x86_64 arm64" ] || return 1
  codesign --verify "$APP" 2>/dev/null
}

build_if_needed() {
  if up_to_date; then echo "$APP is up to date, not built again"; else build; fi
}

# tool <name> <tools/name.swift> <Sources files...>: builds build/<name> for this Mac
tool() {
  local name=$1 src=$2; shift 2
  swiftc_for "$(uname -m)" -module-name "$name" -o "$OUT/$name" "$src" "$@" \
    -framework AppKit -framework Metal -framework CoreGraphics -framework ImageIO \
    -framework UniformTypeIdentifiers
  codesign --force --sign - "$OUT/$name"
}
MOIRE_GPU=(Sources/MoireSettings.swift Sources/MoireShaders.swift Sources/MoireGPU.swift Sources/BoulderOpalSettings.swift Sources/BoulderOpalShaders.swift Sources/BoulderOpalGPU.swift)
MELT_GPU=(Sources/MeltSettings.swift Sources/MeltShaders.swift Sources/MeltRenderer.swift)

quit_running() {
  killall MoireDesk 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -xq MoireDesk || return 0; sleep 0.3; done
}

# The screensaver takes a picture of the screen, which needs Screen Recording permission. This
# build is signed ad hoc, so to macOS every new build is a new program and a permission given to
# an older build no longer fits. Forget it (MoireDesk's own entry only): macOS then asks again.
forget_permission() {
  tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true
}

case "${1:-build}" in
  build) build ;;
  install)
    build_if_needed
    quit_running
    # Delete the old copy first, never copy over it: macOS caches a running program's code
    # signature, and an app rewritten in place no longer matches it, so macOS kills it at launch.
    rm -rf "$DEST"
    mkdir -p "$HOME/Applications"
    ditto "$APP" "$DEST"
    forget_permission
    open "$DEST"
    echo "installed $DEST: look for the hexagon icon in the menu bar."
    echo "For the screensaver, allow MoireDesk under System Settings → Privacy & Security →"
    echo "Screen & System Audio Recording, then choose Quit & Reopen." ;;
  uninstall)
    quit_running
    rm -rf "$DEST" "$HOME/Library/Logs/MoireDesk"
    defaults delete "$BUNDLE_ID" 2>/dev/null || true
    forget_permission
    echo "removed $DEST, its settings, its log and its Screen Recording permission. If Start at"
    echo "Login was on, also remove MoireDesk in System Settings → General → Login Items & Extensions." ;;
  test)
    tool moiretest tools/moiretest.swift "${MOIRE_GPU[@]}"
    tool melttest tools/melttest.swift "${MELT_GPU[@]}"
    "$OUT/moiretest" "$OUT/test-out"
    "$OUT/melttest" "$OUT/test-out" ;;
  demo)
    tool demo tools/demo.swift "${MOIRE_GPU[@]}"
    "$OUT/demo" "$OUT/demo-frames" ;;
  meltdemo)
    tool meltdemo tools/meltdemo.swift "${MELT_GPU[@]}"
    # seed 23 (where the waterfalls fall), 30 s of melt, every 3rd step kept
    "$OUT/meltdemo" "$OUT/melt-frames" 23 30 3 ;;
  dist)
    build_if_needed
    rm -f "$OUT/MoireDesk.zip"
    ditto -c -k --keepParent --norsrc --noextattr --noacl "$APP" "$OUT/MoireDesk.zip"
    echo "packed $OUT/MoireDesk.zip" ;;
  *) echo "usage: ./build.sh [build | install | uninstall | test | dist | demo | meltdemo]" >&2; exit 1 ;;
esac
