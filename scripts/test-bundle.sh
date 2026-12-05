#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

./scripts/bundle.sh
APP_DIR="$ROOT_DIR/build/Axiom.app"
RENDER_BUNDLE="$APP_DIR/Contents/Resources/Axiom_AxiomRender.bundle"
RETIRED_FILE="$(mktemp "$RENDER_BUNDLE/Contents/Resources/retired.XXXXXXXX")"
trap 'rm -f "$RETIRED_FILE"' EXIT

./scripts/bundle.sh
if [[ -e "$RETIRED_FILE" ]]; then
    echo "The replacement app contains a retired resource" >&2
    exit 1
fi

shopt -s nullglob
for bundle in "$ROOT_DIR/.build/release"/*.bundle; do
    bundle_name="$(basename "$bundle")"
    diff -qr "$bundle/Contents/Resources" "$APP_DIR/Contents/Resources/$bundle_name/Contents/Resources"
    diff -qr "$bundle/Contents/Resources" "$APP_DIR/Contents/MacOS/$bundle_name/Contents/Resources"
done
codesign --verify --deep --strict "$APP_DIR"
