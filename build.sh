#!/usr/bin/env bash
set -euo pipefail

# Build "Doggy Bag.app" into build/, for running on this Mac.
# Usage: ./build.sh [--debug]
#
# A Swift package, not an Xcode project: swift builds the binary, and
# scripts/assemble-app.sh builds the bundle around it, as it does for
# release.sh. The bundle is signed ad hoc and not notarized; release.sh signs
# with the Developer ID and notarizes.
#
# --debug builds the one that can talk to tools/fake_takeout.py. Only it gets
# the key that allows plain http to this Mac; a release never has it.

cd "$(dirname "$0")"

APP_PATH="build/Doggy Bag.app"
CONFIG=release
[[ "${1:-}" == --debug ]] && CONFIG=debug

# The version lives once, in DoggyBagApp.swift, and the minimum macOS once, in
# Package.swift; the Info.plist is written from both.
VERSION=$(sed -n 's/^let appVersion = "\(.*\)"$/\1/p' Sources/DoggyBag/DoggyBagApp.swift)
MIN_MACOS=$(sed -n 's/.*\.macOS("\([0-9.]*\)").*/\1/p' Package.swift)
[[ -n "$VERSION" ]]   || { echo "No appVersion in DoggyBagApp.swift" >&2; exit 1; }
[[ -n "$MIN_MACOS" ]] || { echo "No .macOS(\"…\") platform in Package.swift" >&2; exit 1; }

swift build -c "$CONFIG"
BIN_DIR=$(swift build -c "$CONFIG" --show-bin-path)
scripts/assemble-app.sh "$BIN_DIR/DoggyBag" "$APP_PATH" "$VERSION" "$MIN_MACOS"

if [[ "$CONFIG" == debug ]]; then
    /usr/libexec/PlistBuddy -c "Add :NSAppTransportSecurity dict" \
        -c "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" "$APP_PATH/Contents/Info.plist"
fi

codesign --force --sign - "$APP_PATH"

echo ""
echo "Built $APP_PATH ($VERSION, $CONFIG)"
echo "Run with: open \"$APP_PATH\""
