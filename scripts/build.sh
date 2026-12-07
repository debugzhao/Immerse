#!/usr/bin/env bash
# Generate the Xcode project and build Immerse.app
# Usage: scripts/build.sh [Debug|Release]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-Debug}"
DERIVED="build/DerivedData"

source "$(dirname "$0")/find-xcode.sh"

# XcodeGen may be installed in ~/.local/bin (built from source)
export PATH="$HOME/.local/bin:$PATH"
command -v xcodegen >/dev/null || { echo "❌ xcodegen not found" >&2; exit 1; }

xcodegen generate --quiet
xcodebuild \
  -project Immerse.xcodeproj \
  -scheme Immerse \
  -configuration "$CONFIG" \
  -derivedDataPath "$DERIVED" \
  -destination 'platform=macOS' \
  -quiet \
  build

echo "✅ $DERIVED/Build/Products/$CONFIG/Immerse.app"
