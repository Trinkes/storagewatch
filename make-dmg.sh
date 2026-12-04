#!/usr/bin/env bash
# Builds dist/StorageWatch.app (via build-app.sh) and wraps it in a DMG:
#
#   dist/StorageWatch-<version>.dmg
#
# The volume is named "StorageWatch" and contains the app plus an Applications
# symlink, so the drag-to-install layout is the standard one.
#
#   ./make-dmg.sh          # release build + DMG
#   ./make-dmg.sh debug    # debug build + DMG
set -euo pipefail

cd "$(dirname "$0")"

CONFIG="${1:-release}"
APP_NAME="StorageWatch"
DIST="dist"
APP="${DIST}/${APP_NAME}.app"
STAGING="${DIST}/${APP_NAME}-dmg-staging"

echo "==> building app (${CONFIG})"
./build-app.sh "${CONFIG}"

if [[ ! -d "${APP}" ]]; then
  echo "error: ${APP} not found — build-app.sh did not produce it" >&2
  exit 1
fi

# Version comes from the built Info.plist (CFBundleShortVersionString).
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP}/Contents/Info.plist")"
if [[ -z "${VERSION}" ]]; then
  echo "error: could not read CFBundleShortVersionString from ${APP}/Contents/Info.plist" >&2
  exit 1
fi

DMG="${DIST}/${APP_NAME}-${VERSION}.dmg"

echo "==> creating ${DMG}"
rm -rf "${STAGING}" "${DMG}"
mkdir -p "${STAGING}"
cp -R "${APP}" "${STAGING}/${APP_NAME}.app"
ln -s /Applications "${STAGING}/Applications"

hdiutil create \
  -volname "${APP_NAME}" \
  -srcfolder "${STAGING}" \
  -ov -format UDZO \
  "${DMG}" >/dev/null

rm -rf "${STAGING}"

echo
echo "Built ${DMG}"
echo "  mount: open ${DMG}   (drag StorageWatch.app to Applications)"
