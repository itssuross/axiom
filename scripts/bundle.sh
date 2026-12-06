#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

swift build -c release

mkdir -p "$ROOT_DIR/build"
STAGING_DIR="$(mktemp -d "$ROOT_DIR/build/.axiom-stage.XXXXXXXX")"
trap 'rm -R "$STAGING_DIR"' EXIT
APP_DIR="$STAGING_DIR/Axiom.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"
RESOURCES_DIR="$APP_DIR/Contents/Resources"

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp -f "$ROOT_DIR/.build/release/AxiomApp" "$MACOS_DIR/axiom"
chmod +x "$MACOS_DIR/axiom"

ICONSET="$STAGING_DIR/AppIcon.iconset"
ICON_MASTER="$STAGING_DIR/AppIcon.png"
mkdir "$ICONSET"

swift -warnings-as-errors - "$ROOT_DIR/assets/AppIcon.png" "$ICON_MASTER" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum IconError: Error {
    case invalidImage
    case encodingFailed
}

let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let pixels = CGContext(
          data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
          bytesPerRow: image.width * 4, space: colorSpace, bitmapInfo: bitmapInfo
      ),
      let data = pixels.data?.assumingMemoryBound(to: UInt8.self)
else { throw IconError.invalidImage }

pixels.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
var left = image.width
var top = image.height
var right = 0
var bottom = 0
for y in 0..<image.height {
    for x in 0..<image.width where data[y * pixels.bytesPerRow + x * 4 + 3] != 0 {
        left = min(left, x)
        top = min(top, y)
        right = max(right, x + 1)
        bottom = max(bottom, y + 1)
    }
}

guard left < right, top < bottom,
      let trimmed = image.cropping(to: CGRect(x: left, y: top, width: right - left, height: bottom - top)),
      let canvas = CGContext(
          data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
          bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo
      )
else { throw IconError.invalidImage }

canvas.clear(CGRect(x: 0, y: 0, width: 1024, height: 1024))
canvas.interpolationQuality = .high
canvas.draw(trimmed, in: CGRect(x: 100, y: 100, width: 824, height: 824))
guard let icon = canvas.makeImage(),
      let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)
else { throw IconError.encodingFailed }

CGImageDestinationAddImage(destination, icon, nil)
guard CGImageDestinationFinalize(destination) else { throw IconError.encodingFailed }
SWIFT

for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ICON_MASTER" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    retina_size=$((size * 2))
    sips -z "$retina_size" "$retina_size" "$ICON_MASTER" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RESOURCES_DIR/AppIcon.icns"

shopt -s nullglob
for bundle in "$ROOT_DIR/.build/release"/*.bundle; do
    bundle_name="$(basename "$bundle")"
    ditto "$bundle" "$RESOURCES_DIR/$bundle_name"
    ditto "$bundle" "$MACOS_DIR/$bundle_name"
done
shopt -u nullglob

VERSION="$(sed -n 's/.*current = "\([^"]*\)".*/\1/p' "$ROOT_DIR/Sources/AxiomCore/AxiomVersion.swift")"
if [[ -z "$VERSION" ]]; then
    echo "Failed to extract AxiomVersion.current" >&2
    exit 1
fi

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Axiom</string>
    <key>CFBundleExecutable</key>
    <string>axiom</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>dev.itssuross.axiom</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Axiom</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_DIR"

swift - "$APP_DIR" "$ROOT_DIR/build/Axiom.app" <<'SWIFT'
import Darwin

let source = CommandLine.arguments[1]
let destination = CommandLine.arguments[2]
if renameatx_np(AT_FDCWD, source, AT_FDCWD, destination, UInt32(RENAME_SWAP)) != 0 {
    if errno != ENOENT || rename(source, destination) != 0 {
        perror("Install Axiom.app")
        exit(EXIT_FAILURE)
    }
}
SWIFT

ln -sf "Axiom.app/Contents/MacOS/axiom" "$ROOT_DIR/build/axiom"
