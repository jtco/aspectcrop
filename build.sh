#!/bin/bash
#
# Builds AspectCrop.app — a native macOS image cropping app.
# Produces AspectCrop.app in this directory, ready to drag into /Applications.
#
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="AspectCrop"
BUNDLE="${APP_NAME}.app"
BUILD_DIR="build"

echo "==> Cleaning previous build"
rm -rf "$BUNDLE" "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
mkdir -p "$BUNDLE/Contents/MacOS"
mkdir -p "$BUNDLE/Contents/Resources"

echo "==> Compiling Swift sources (arm64, optimized)"
xcrun swiftc \
	-O \
	-target arm64-apple-macos13.0 \
	-framework SwiftUI \
	-framework AppKit \
	-framework ImageIO \
	-framework CoreImage \
	-framework UniformTypeIdentifiers \
	-parse-as-library \
	Sources/*.swift \
	-o "$BUILD_DIR/$APP_NAME"

echo "==> Assembling app bundle"
cp "$BUILD_DIR/$APP_NAME" "$BUNDLE/Contents/MacOS/$APP_NAME"
cp Info.plist "$BUNDLE/Contents/Info.plist"

# Generate an icon if iconutil + our generator are available.
if [ -f "make_icon.sh" ]; then
	echo "==> Generating app icon"
	bash make_icon.sh "$BUNDLE/Contents/Resources/AppIcon.icns" || echo "   (icon generation skipped)"
fi

# Ad-hoc code sign so Gatekeeper lets it run locally after drag-install.
echo "==> Ad-hoc code signing"
codesign --force --deep --sign - "$BUNDLE" 2>/dev/null || echo "   (codesign skipped)"

echo ""
echo "✅ Built $BUNDLE"
echo "   Run it:      open ./$BUNDLE"
echo "   Install it:  drag $BUNDLE into your Applications folder"
