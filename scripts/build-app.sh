#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
APP_NAME="PS5 OS.app"
INSTALL_DIR="${PS5OS_INSTALL_DIR:-$HOME/Applications}"
APP_OUT="$INSTALL_DIR/$APP_NAME"
CERT_NAME="${PS5OS_SIGN_IDENTITY:-PS5 OS Local Dev}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

cd "$ROOT_DIR"

echo "Building PS5OS ($CONFIG)..."
swift build -c "$CONFIG"

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/PS5OS"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

mkdir -p "$INSTALL_DIR"
rm -rf "$APP_OUT"
mkdir -p "$APP_OUT/Contents/MacOS" "$APP_OUT/Contents/Resources"

cp "$BIN_PATH" "$APP_OUT/Contents/MacOS/PS5OS"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_OUT/Contents/Info.plist"

if [[ -f "$ROOT_DIR/assets/icon.svg" ]]; then
  cp "$ROOT_DIR/assets/icon.svg" "$APP_OUT/Contents/Resources/icon.svg"
fi

chmod +x "$APP_OUT/Contents/MacOS/PS5OS"

# Prefer a persistent local Code Signing certificate so macOS Accessibility / Mic / Speech
# permissions survive every rebuild without having to remove & re-add PS5 OS in System Settings!
CERT_HASH="$(security find-certificate -c "$CERT_NAME" -Z "$KEYCHAIN" 2>/dev/null | awk '/SHA-1 hash:/ {print $3; exit}' || true)"

if [[ -n "$CERT_HASH" ]]; then
  echo "Code signing $APP_OUT with '$CERT_NAME' ($CERT_HASH)..."
  codesign --force --deep --sign "$CERT_HASH" \
    --requirements "=designated => identifier \"com.ps5os.controller\" and certificate leaf = H\"$CERT_HASH\"" \
    "$APP_OUT"
else
  echo "No '$CERT_NAME' cert found; falling back to ad-hoc signing (run ./scripts/setup-local-cert.sh for persistent Accessibility permissions)."
  codesign --force --deep --sign - "$APP_OUT"
fi

echo "Built: $APP_OUT"
