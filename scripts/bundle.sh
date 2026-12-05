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

cp -f "$ROOT_DIR/.build/release/AxiomApp" "$MACOS_DIR/Axiom"
chmod +x "$MACOS_DIR/Axiom"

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
    <key>CFBundleExecutable</key>
    <string>Axiom</string>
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

ln -sf "Axiom.app/Contents/MacOS/Axiom" "$ROOT_DIR/build/axiom"
