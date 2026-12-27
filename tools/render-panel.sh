#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:-build/panel-preview}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/panel-preview.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT

swiftc -Onone -D PANEL_PREVIEW -target "$(uname -m)-apple-macos13.0" \
    Sources/*.swift Sources/Model/*.swift tools/panel-preview/PanelPreview.swift \
    -framework Cocoa -framework SwiftUI -o "$scratch/render-panel"
"$scratch/render-panel" "$output"
