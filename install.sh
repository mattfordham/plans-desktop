#!/usr/bin/env bash
set -euo pipefail

# Run from the script's own directory so relative paths are stable.
cd "$(dirname "${BASH_SOURCE[0]}")"

APP="Plans.app"
# Install destination. Override with: DEST_DIR=~/Applications ./install.sh
DEST_DIR="${DEST_DIR:-/Applications}"
DEST="$DEST_DIR/$APP"

# Build the release binary.
# Pass the SDK version to the linker explicitly. Without it, SwiftPM's build
# system records the deployment target (15.0) as the SDK version, and macOS then
# draws the app in its old compatibility appearance instead of the current one.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
swift build -c release \
  -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$SDK_VERSION"
BIN_PATH="$(swift build -c release --show-bin-path)"

# Recreate the .app bundle cleanly each run.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

# Copy the static Info.plist into the bundle.
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Copy the app icon into the bundle's Resources directory. CFBundleIconFile in
# Info.plist points at "Plans", which macOS resolves to Plans.icns here.
mkdir -p "$APP/Contents/Resources"
cp Resources/Plans.icns "$APP/Contents/Resources/Plans.icns"

# Build the work-task Agent SDK tool (Node) and bundle it into the .app so the
# app can hand a task off to it at runtime. Produces Tools/work-task/dist/
# (run-task.js plus a minimal node_modules), copied into
# Contents/Resources/work-task/.
(
  cd Tools/work-task
  npm install
  npm run build
)
cp -R Tools/work-task/dist "$APP/Contents/Resources/work-task"

# Copy (do NOT symlink) the release executable into the bundle so the app is
# self-contained and keeps working once moved out of this repo.
cp "$BIN_PATH/Plans" "$APP/Contents/MacOS/Plans"

# Install into the destination, replacing any prior copy.
mkdir -p "$DEST_DIR"
rm -rf "$DEST"
cp -R "$APP" "$DEST"

echo "Installed $APP to $DEST"
echo "Launch it from Spotlight/Launchpad, or run: open \"$DEST\""
