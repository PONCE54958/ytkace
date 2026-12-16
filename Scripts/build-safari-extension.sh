#!/usr/bin/env bash
set -euo pipefail

# Builds the Open in YTKACE Safari extension.
# usage: build-safari-extension.sh out_dir [iphoneos|iphonesimulator]
if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: build-safari-extension.sh out_dir [iphoneos|iphonesimulator]" >&2
  exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/SafariExtension"
SDK="${2:-iphoneos}"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)/OpenInYTKACE.appex"

case "$SDK" in
  iphoneos) TARGET="arm64-apple-ios15.0"; PLATFORM="iPhoneOS" ;;
  iphonesimulator) TARGET="arm64-apple-ios15.0-simulator"; PLATFORM="iPhoneSimulator" ;;
  *) echo "unknown sdk $SDK" >&2; exit 2 ;;
esac

rm -rf "$OUT"
mkdir -p "$OUT"
cp -R "$SRC/Resources/." "$OUT/"
cp "$SRC/Info.plist" "$OUT/Info.plist"

if [[ "$(uname -s)" == "Darwin" ]]; then
  plutil -replace CFBundleSupportedPlatforms -json "[\"$PLATFORM\"]" "$OUT/Info.plist"
  xcrun -sdk "$SDK" clang -target "$TARGET" -isysroot "$(xcrun -sdk "$SDK" --show-sdk-path)" \
    -fobjc-arc -fapplication-extension -Os \
    -e _NSExtensionMain -framework Foundation \
    -o "$OUT/OpenInYTKACE" "$SRC/SafariWebExtensionHandler.m"
else
  # The IPA is packaged on Linux with the Theos toolchain, so use the same
  # clang and iPhoneOS SDK instead of xcrun/plutil (macOS-only).
  TOOLCHAIN="${THEOS:-$HOME/theos}/toolchain/linux/iphone"
  SDK_PATH="$(ls -d "${THEOS:-$HOME/theos}"/sdks/iPhoneOS*.sdk 2>/dev/null | tail -n 1 || true)"
  if [[ -z "$SDK_PATH" ]]; then
    SDK_PATH="$(ls -d "${THEOS:-$HOME/theos}"/sdks/*.sdk 2>/dev/null | tail -n 1 || true)"
  fi
  if [[ ! -x "$TOOLCHAIN/bin/clang" || ! -d "$SDK_PATH" ]]; then
    echo "Theos clang or iPhoneOS SDK not found ($TOOLCHAIN, $SDK_PATH)" >&2
    exit 1
  fi
  python3 - "$OUT/Info.plist" "$PLATFORM" <<'PY'
import plistlib
import sys
path, platform = sys.argv[1], sys.argv[2]
with open(path, "rb") as handle:
    info = plistlib.load(handle)
info["CFBundleSupportedPlatforms"] = [platform]
with open(path, "wb") as handle:
    plistlib.dump(info, handle)
PY
  "$TOOLCHAIN/bin/clang" -target "$TARGET" -isysroot "$SDK_PATH" \
    -fobjc-arc -fapplication-extension -Os \
    -e _NSExtensionMain -framework Foundation \
    -o "$OUT/OpenInYTKACE" "$SRC/SafariWebExtensionHandler.m"
fi

echo "$OUT"
