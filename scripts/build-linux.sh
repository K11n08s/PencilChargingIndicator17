#!/bin/bash
# Builds the rootless .deb on Linux without Theos.
#   TC  = bin directory of an iOS toolchain (e.g. L1ghtmann/llvm-project release)
#   SDK = path to an iPhoneOS SDK (e.g. theos/sdks iPhoneOS16.5.sdk)
set -euo pipefail
cd "$(dirname "$0")/.."
: "${TC:?Set TC to the toolchain bin directory}" "${SDK:?Set SDK to an iPhoneOS SDK}"
export PATH="$TC:$PATH"
mkdir -p build
for A in arm64 arm64e; do
  clang -target "$A-apple-ios15.0" -isysroot "$SDK" -fobjc-arc -fno-exceptions -Os -Wall -Wextra \
    -Wno-unused-parameter -Wno-arc-performSelector-leaks -dynamiclib \
    -install_name @rpath/PencilChargingIndicator17.dylib \
    -framework Foundation -framework UIKit -framework QuartzCore \
    -framework CoreGraphics -framework CoreFoundation Tweak.m -o "build/$A.dylib"
  strip -x "build/$A.dylib"
done
python3 scripts/package.py "$TC"
