#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-3.7.0}"
ARCH="$(uname -m)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/SingLite.app"
ZIP_PATH="$DIST_DIR/SingLite-v${VERSION}-macOS-${ARCH}.zip"

"$ROOT_DIR/scripts/build_app.sh"

echo "Creating GitHub Release archive: $ZIP_PATH"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "SHA-256 checksum:"
shasum -a 256 "$ZIP_PATH"
echo "Release ZIP ready at: $ZIP_PATH"
