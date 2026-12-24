#!/bin/bash
# 編出未簽名的 IPA（由 SideStore / LiveContainer 重新簽名）。
# macOS（有 Xcode）：./build.sh
# Linux（clang + lld）：SDK=/path/to/iPhoneOS16.5.sdk ./build.sh
set -euo pipefail
cd "$(dirname "$0")"
OUT=${OUT:-../dist}
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
APP=$WORK/Payload/PhotoMover.app
mkdir -p "$APP" "$OUT"

FLAGS=(-target arm64-apple-ios15.0 -fobjc-arc -Os -Wall -Wextra -Wno-unused-parameter -Werror=unguarded-availability-new
       -framework Foundation -framework UIKit -framework Photos -framework CoreGraphics -Wl,-headerpad,0x2000)
if [ "$(uname)" = Darwin ]; then
  CC=(xcrun -sdk iphoneos clang)
else
  : "${SDK:?請設定 SDK=iPhoneOS SDK 的路徑}"
  CC=(clang -isysroot "$SDK" -fuse-ld=lld -Wl,-adhoc_codesign)
fi
"${CC[@]}" "${FLAGS[@]}" src/*.m -o "$APP/PhotoMover"
cp Info.plist icons/*.png "$APP/"
printf 'APPL????' > "$APP/PkgInfo"
rm -f "$OUT/PhotoMover.ipa"
IPA=$(cd "$OUT" && pwd)/PhotoMover.ipa
(cd "$WORK" && zip -qr -X "$IPA" Payload)
echo "$IPA"
