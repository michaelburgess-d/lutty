#!/usr/bin/env bash
set -euo pipefail

DEST_DIR="$HOME/Applications"
LAUNCH=1
VERIFY_ONLY=0

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--dest DIR] [--no-launch] [--verify-only]

Verifies Lutty.app.zip and lutty-cli, strips quarantine attributes, re-signs locally,
installs into DIR/Lutty.app and DIR/Lutty-CLI/ (including Lutty_CRNNoise.bundle and
Lutty_Models.bundle when present; default DIR: \$HOME/Applications), and opens Lutty.app.
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dest)
      [ "$#" -ge 2 ] || { echo "Missing value for --dest" >&2; exit 2; }
      DEST_DIR="$2"
      shift 2
      ;;
    --no-launch)
      LAUNCH=0
      shift
      ;;
    --verify-only)
      VERIFY_ONLY=1
      LAUNCH=0
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo "Verifying SHA-256 checksums in: $SCRIPT_DIR"
(cd "$SCRIPT_DIR" && /usr/bin/shasum -a 256 -c Lutty.app.zip.sha256)
if [ -f "$SCRIPT_DIR/SHA256SUMS.txt" ]; then
  (cd "$SCRIPT_DIR" && /usr/bin/shasum -a 256 -c SHA256SUMS.txt)
fi

echo "Unpacking Lutty.app.zip..."
/usr/bin/ditto -x -k "$SCRIPT_DIR/Lutty.app.zip" "$WORK_DIR"
STAGED_APP="$WORK_DIR/Lutty.app"
[ -d "$STAGED_APP" ] || { echo "Unpacked Lutty.app missing!" >&2; exit 1; }

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$STAGED_APP/Contents/Info.plist")"
if [ "$BUNDLE_ID" != "com.michaelburgess-d.lutty" ]; then
  echo "Unexpected CFBundleIdentifier: $BUNDLE_ID" >&2
  exit 1
fi

/usr/bin/xattr -dr com.apple.quarantine "$STAGED_APP" 2>/dev/null || true
/usr/bin/codesign --force --deep --sign - "$STAGED_APP" >/dev/null 2>&1 || /usr/bin/codesign --force --sign - "$STAGED_APP" >/dev/null
/usr/bin/codesign --verify --deep --strict "$STAGED_APP"

mkdir -p "$WORK_DIR/Lutty-CLI"
cp "$SCRIPT_DIR/lutty-cli" "$WORK_DIR/Lutty-CLI/lutty-cli"
/usr/bin/ditto "$SCRIPT_DIR/Lutty_CRNNoise.bundle" "$WORK_DIR/Lutty-CLI/Lutty_CRNNoise.bundle"
if [ -d "$SCRIPT_DIR/Lutty_Models.bundle" ]; then
  /usr/bin/ditto "$SCRIPT_DIR/Lutty_Models.bundle" "$WORK_DIR/Lutty-CLI/Lutty_Models.bundle"
fi
chmod 755 "$WORK_DIR/Lutty-CLI/lutty-cli"
/usr/bin/xattr -dr com.apple.quarantine "$WORK_DIR/Lutty-CLI" 2>/dev/null || true
/usr/bin/codesign --force --sign - "$WORK_DIR/Lutty-CLI/lutty-cli" >/dev/null
/usr/bin/codesign --verify --strict "$WORK_DIR/Lutty-CLI/lutty-cli"

if [ "$VERIFY_ONLY" -eq 1 ]; then
  echo "Verification succeeded (verify-only mode)."
  exit 0
fi

mkdir -p "$DEST_DIR"
APP_DEST="$DEST_DIR/Lutty.app"
APP_BACKUP="$DEST_DIR/.Lutty.app.prev.$$"
CLI_DEST="$DEST_DIR/Lutty-CLI"
CLI_BACKUP="$DEST_DIR/.Lutty-CLI.prev.$$"

rm -rf "$APP_BACKUP" "$CLI_BACKUP"
if [ -e "$APP_DEST" ]; then
  mv "$APP_DEST" "$APP_BACKUP"
fi
if ! /usr/bin/ditto "$STAGED_APP" "$APP_DEST"; then
  [ -e "$APP_BACKUP" ] && mv "$APP_BACKUP" "$APP_DEST"
  echo "Failed to install Lutty.app to $APP_DEST" >&2
  exit 1
fi
rm -rf "$APP_BACKUP"
/usr/bin/xattr -dr com.apple.quarantine "$APP_DEST" 2>/dev/null || true
/usr/bin/codesign --verify --deep --strict "$APP_DEST"

if [ -e "$CLI_DEST" ]; then
  mv "$CLI_DEST" "$CLI_BACKUP"
fi
if ! /usr/bin/ditto "$WORK_DIR/Lutty-CLI" "$CLI_DEST"; then
  [ -e "$CLI_BACKUP" ] && mv "$CLI_BACKUP" "$CLI_DEST"
  echo "Failed to install Lutty-CLI to $CLI_DEST" >&2
  exit 1
fi
rm -rf "$CLI_BACKUP"
/usr/bin/xattr -dr com.apple.quarantine "$CLI_DEST" 2>/dev/null || true
/usr/bin/codesign --verify --strict "$CLI_DEST/lutty-cli"

echo "Installed Lutty.app -> $APP_DEST"
echo "Installed lutty-cli -> $CLI_DEST/lutty-cli"
if [ -d "$CLI_DEST/Lutty_Models.bundle" ]; then
  echo "Installed bundled models -> $CLI_DEST/Lutty_Models.bundle"
fi

if [ "$LAUNCH" -eq 1 ]; then
  echo "Launching $APP_DEST..."
  /usr/bin/open -n "$APP_DEST"
fi
