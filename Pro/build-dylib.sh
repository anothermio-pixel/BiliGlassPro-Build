#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
output=${1:-build/BiliGlassPro.dylib}
mkdir -p "$(dirname "$output")"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos clang -isysroot "$sdk" -target arm64-apple-ios26.0 \
  -O2 -fobjc-arc -fblocks -Wall -Wextra -Wno-unused-parameter -dynamiclib \
  -install_name @rpath/BiliGlassPro.dylib \
  -framework Foundation -framework UIKit -framework QuartzCore -framework CoreGraphics \
  BGProCore.m BiliGlassPro.m -o "$output"
test "$(xcrun lipo -archs "$output")" = arm64
xcrun otool -D "$output"
