#!/usr/bin/env bash
# Assembles dist/StorageWatch.app from the SwiftPM release build.
#
#   ./build-app.sh            # release build (default)
#   ./build-app.sh debug      # debug build
set -euo pipefail

cd "$(dirname "$0")"

CONFIG="${1:-release}"
APP_NAME="StorageWatch"
BUNDLE_ID="pt.trinkes.storagewatch"
VERSION="1.4.1"
DIST="dist"
APP="${DIST}/${APP_NAME}.app"

echo "==> swift build -c ${CONFIG}"
swift build -c "${CONFIG}"

BIN_DIR="$(swift build -c "${CONFIG}" --show-bin-path)"
BIN="${BIN_DIR}/${APP_NAME}"
if [[ ! -x "${BIN}" ]]; then
  echo "error: built binary not found at ${BIN}" >&2
  exit 1
fi

echo "==> assembling ${APP}"
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "${BIN}" "${APP}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP}/Contents/MacOS/${APP_NAME}"

cat > "${APP}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Fábio Costa. StorageWatch moves everything it removes to the Trash.</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "${APP}/Contents/PkgInfo"

# --- Optional icon (CoreGraphics -> iconutil). Skipped silently if anything is missing.
build_icon() {
  command -v iconutil >/dev/null 2>&1 || return 0
  local work
  work="$(mktemp -d)"
  trap 'rm -rf "${work}"' RETURN
  mkdir -p "${work}/AppIcon.iconset"
  cat > "${work}/icon.swift" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO

let iconset = CommandLine.arguments[1]
// name -> pixel size
let variants: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

func draw(_ size: Int) -> CGImage? {
    guard let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    let s = CGFloat(size)
    let radius = s * 0.22
    ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: s, height: s),
                       cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.clip()
    ctx.setFillColor(CGColor(red: 0.10, green: 0.12, blue: 0.17, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))

    let center = CGPoint(x: s / 2, y: s / 2)
    ctx.setLineCap(.round)
    ctx.setLineWidth(s * 0.10)
    ctx.setStrokeColor(CGColor(red: 0.30, green: 0.72, blue: 1.0, alpha: 1))
    ctx.addArc(center: center, radius: s * 0.32, startAngle: .pi * 0.78, endAngle: .pi * 2.22, clockwise: false)
    ctx.strokePath()

    ctx.setStrokeColor(CGColor(red: 0.99, green: 0.62, blue: 0.24, alpha: 1))
    ctx.addArc(center: center, radius: s * 0.32, startAngle: .pi * 0.78, endAngle: .pi * 1.30, clockwise: false)
    ctx.strokePath()

    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.setLineWidth(s * 0.07)
    ctx.move(to: center)
    ctx.addLine(to: CGPoint(x: center.x + s * 0.20, y: center.y + s * 0.13))
    ctx.strokePath()
    ctx.setFillColor(.white)
    ctx.fillEllipse(in: CGRect(x: center.x - s * 0.05, y: center.y - s * 0.05, width: s * 0.10, height: s * 0.10))
    return ctx.makeImage()
}

for (name, pixels) in variants {
    guard let image = draw(pixels) else { continue }
    let url = URL(fileURLWithPath: iconset).appendingPathComponent("\(name).png")
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { continue }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}
SWIFT
  if swift "${work}/icon.swift" "${work}/AppIcon.iconset" >/dev/null 2>&1 \
     && iconutil -c icns "${work}/AppIcon.iconset" -o "${APP}/Contents/Resources/AppIcon.icns" 2>/dev/null; then
    echo "==> icon written"
  fi
}
build_icon || true

# --- Code signature: a stable identity keeps TCC folder grants across rebuilds.
# Uses the first valid "Apple Development" identity if present, else ad-hoc.
if command -v codesign >/dev/null 2>&1; then
  SIGN_ID="$(security find-identity -p codesigning -v 2>/dev/null | awk -F'"' '/Apple Development/{print $2; exit}')"
  if [ -n "${SIGN_ID}" ] && codesign --force --deep --sign "${SIGN_ID}" "${APP}" >/dev/null 2>&1; then
    echo "==> signed with: ${SIGN_ID}"
  elif codesign --force --deep --sign - "${APP}" >/dev/null 2>&1; then
    echo "==> ad-hoc signed (no stable identity found — TCC will re-prompt after rebuilds)"
  else
    echo "warning: codesign failed (app still runs; notifications fall back to NSUserNotification)"
  fi
fi

echo
echo "Built ${APP}"
echo "  headless check:  ${APP}/Contents/MacOS/${APP_NAME} --dump-json"
echo "  fake mode check: STORAGEWATCH_FAKE=1 ${APP}/Contents/MacOS/${APP_NAME} --dump-json"
echo "  launch:          open ${APP}"
