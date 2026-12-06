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
XCASSETS="$STAGING_DIR/Assets.xcassets"
APPICONSET="$XCASSETS/AppIcon.appiconset"
ICON_MASTER="$STAGING_DIR/AppIcon.png"
mkdir -p "$ICONSET" "$APPICONSET"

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
let opaqueAlphaThreshold: UInt8 = 200
let minSpan = max(1, min(image.width, image.height) / 64)
var rowCounts = [Int](repeating: 0, count: image.height)
var colCounts = [Int](repeating: 0, count: image.width)
for y in 0..<image.height {
    let rowOffset = y * pixels.bytesPerRow
    for x in 0..<image.width where data[rowOffset + x * 4 + 3] >= opaqueAlphaThreshold {
        rowCounts[y] += 1
        colCounts[x] += 1
    }
}

guard let rawLeft = colCounts.firstIndex(where: { $0 >= minSpan }),
      let rawRightIndex = colCounts.lastIndex(where: { $0 >= minSpan }),
      let rawTop = rowCounts.firstIndex(where: { $0 >= minSpan }),
      let rawBottomIndex = rowCounts.lastIndex(where: { $0 >= minSpan })
else { throw IconError.invalidImage }

let rawWidth = rawRightIndex - rawLeft + 1
let rawHeight = rawBottomIndex - rawTop + 1
let side = min(max(rawWidth, rawHeight), min(image.width, image.height))
let cropX = min(max(0, rawLeft - (side - rawWidth) / 2), image.width - side)
let cropY = min(max(0, rawTop - (side - rawHeight) / 2), image.height - side)

guard let trimmed = image.cropping(to: CGRect(x: cropX, y: cropY, width: side, height: side)),
      let canvas = CGContext(
          data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
          bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmapInfo
      )
else { throw IconError.invalidImage }

canvas.clear(CGRect(x: 0, y: 0, width: 1024, height: 1024))
canvas.interpolationQuality = .high
canvas.draw(trimmed, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
guard let icon = canvas.makeImage(),
      let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)
else { throw IconError.encodingFailed }

CGImageDestinationAddImage(destination, icon, nil)
guard CGImageDestinationFinalize(destination) else { throw IconError.encodingFailed }
SWIFT

for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ICON_MASTER" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    cp "$ICONSET/icon_${size}x${size}.png" "$APPICONSET/icon_${size}x${size}.png"
    retina_size=$((size * 2))
    sips -z "$retina_size" "$retina_size" "$ICON_MASTER" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
    cp "$ICONSET/icon_${size}x${size}@2x.png" "$APPICONSET/icon_${size}x${size}@2x.png"
done

cat > "$XCASSETS/Contents.json" <<'JSON'
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON

cat > "$APPICONSET/Contents.json" <<'JSON'
{
  "images" : [
    { "filename" : "icon_16x16.png", "idiom" : "mac", "scale" : "1x", "size" : "16x16" },
    { "filename" : "icon_16x16@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "16x16" },
    { "filename" : "icon_32x32.png", "idiom" : "mac", "scale" : "1x", "size" : "32x32" },
    { "filename" : "icon_32x32@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "32x32" },
    { "filename" : "icon_128x128.png", "idiom" : "mac", "scale" : "1x", "size" : "128x128" },
    { "filename" : "icon_128x128@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "128x128" },
    { "filename" : "icon_256x256.png", "idiom" : "mac", "scale" : "1x", "size" : "256x256" },
    { "filename" : "icon_256x256@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "256x256" },
    { "filename" : "icon_512x512.png", "idiom" : "mac", "scale" : "1x", "size" : "512x512" },
    { "filename" : "icon_512x512@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "512x512" }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON

xcrun actool "$XCASSETS" \
    --compile "$RESOURCES_DIR" \
    --platform macosx \
    --minimum-deployment-target 26.0 \
    --app-icon AppIcon \
    --output-partial-info-plist "$STAGING_DIR/assetcatalog_generated_info.plist" >/dev/null

iconutil -c icns "$ICONSET" -o "$RESOURCES_DIR/AppIcon.icns"

xcrun -sdk macosx metal \
    -mmacosx-version-min=26.0 \
    -c "$ROOT_DIR/Sources/AxiomRender/Metal/EditorShaders.metal" \
    -o "$STAGING_DIR/EditorShaders.air"
xcrun -sdk macosx metallib \
    "$STAGING_DIR/EditorShaders.air" \
    -o "$RESOURCES_DIR/AxiomShaders.metallib"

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
    <key>CFBundleIconName</key>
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
