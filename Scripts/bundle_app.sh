#!/usr/bin/env bash
set -euo pipefail

# Builds and packages `IPP OIDC.app` with Sparkle 2 embedded and ad-hoc signed inside-out.
# Env vars:
#   APP_VERSION      Semantic version (default: 0.1.0)
#   APP_BUILD        Monotonic build number (default: 1)
#   UNIVERSAL        Set to 1 to build arm64 + x86_64 universal binary (default: 0)
#   SU_FEED_URL      Sparkle appcast feed URL (default: GitHub Releases latest appcast.xml)
#   SU_PUBLIC_ED_KEY Sparkle Ed25519 base64 public key (optional)
#   OUTPUT_DIR       Destination directory (default: dist)

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_VERSION="${APP_VERSION:-0.1.0}"
APP_BUILD="${APP_BUILD:-1}"
UNIVERSAL="${UNIVERSAL:-0}"
SU_FEED_URL="${SU_FEED_URL:-https://github.com/CarsonF/ipp-oidc-macos/releases/latest/download/appcast.xml}"
SU_PUBLIC_ED_KEY="${SU_PUBLIC_ED_KEY:-}"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT_DIR/dist}"

cd "$ROOT_DIR"

if [[ "$UNIVERSAL" == "1" ]]; then
  swift build -c release --arch arm64 --arch x86_64
  BIN_DIR="$ROOT_DIR/.build/apple/Products/Release"
else
  swift build -c release
  BIN_DIR="$(swift build -c release --show-bin-path)"
fi

EXECUTABLE="$BIN_DIR/IppOidcApp"
if [[ ! -f "$EXECUTABLE" ]]; then
  echo "Missing built executable at $EXECUTABLE" >&2
  exit 1
fi

SPARKLE_FRAMEWORK="$(find "$ROOT_DIR/.build" -type d -name "Sparkle.framework" -path "*macos*" | head -n 1 || true)"
if [[ -z "$SPARKLE_FRAMEWORK" ]]; then
  SPARKLE_FRAMEWORK="$(find "$ROOT_DIR/.build" -type d -name "Sparkle.framework" | head -n 1 || true)"
fi
if [[ -z "$SPARKLE_FRAMEWORK" ]]; then
  echo "Could not locate Sparkle.framework in .build" >&2
  exit 1
fi

APP_BUNDLE="$OUTPUT_DIR/IPP OIDC.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/Frameworks"

cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/IppOidcApp"
chmod +x "$APP_BUNDLE/Contents/MacOS/IppOidcApp"

# Preserve symlinks inside Sparkle.framework.
ditto "$SPARKLE_FRAMEWORK" "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"

# Render AppIcon.icns.
python3 "$ROOT_DIR/Scripts/generate_icon.py" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

# Render Info.plist from template.
python3 - "$ROOT_DIR/Resources/Info.plist.template" "$APP_BUNDLE/Contents/Info.plist" \
  "$APP_VERSION" "$APP_BUILD" "$SU_FEED_URL" "$SU_PUBLIC_ED_KEY" <<'PY'
import sys
src, dst, ver, build, feed, pubkey = sys.argv[1:7]
with open(src, "r", encoding="utf-8") as fh:
    text = fh.read()
text = (
    text.replace("__VERSION__", ver)
    .replace("__BUILD__", build)
    .replace("__SU_FEED_URL__", feed)
    .replace("__SU_PUBLIC_ED_KEY__", pubkey)
)
with open(dst, "w", encoding="utf-8") as fh:
    fh.write(text)
PY

# Ad-hoc sign Sparkle internals from the inside out before signing the outer app bundle.
SPARKLE_VER="$APP_BUNDLE/Contents/Frameworks/Sparkle.framework/Versions/B"
for nested in \
  "$SPARKLE_VER/XPCServices/Installer.xpc" \
  "$SPARKLE_VER/XPCServices/Downloader.xpc" \
  "$SPARKLE_VER/Updater.app" \
  "$SPARKLE_VER/Autoupdate" \
  "$SPARKLE_VER/Sparkle" \
  "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
do
  if [[ -e "$nested" ]]; then
    codesign --force --sign - "$nested"
  fi
done

codesign --force --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Bundled and verified: $APP_BUNDLE"
