#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
OUT=${1:-out}
SDK=$(xcrun -sdk iphoneos --show-sdk-path)
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
NAME=zxscore
for A in arm64e arm64; do
  xcrun -sdk iphoneos clang -target $A-apple-ios16.0 -isysroot "$SDK" -fobjc-arc -fblocks -O2 \
    -dynamiclib -o "$B/$A.dylib" hook.m -framework Foundation -framework UIKit -framework WebKit \
    -install_name /var/jb/Library/MobileSubstrate/DynamicLibraries/zxscore.dylib
done
lipo -create "$B/arm64e.dylib" "$B/arm64.dylib" -output "$B/$NAME.dylib"
codesign -f -s - "$B/$NAME.dylib"
mkdir -p "$OUT"; cp "$B/$NAME.dylib" "$OUT/$NAME.dylib"; cp zxscore.plist "$OUT/zxscore.plist"
echo "built $OUT/$NAME.dylib"
