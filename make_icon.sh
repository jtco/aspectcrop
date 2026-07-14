#!/bin/bash
#
# Generates AppIcon.icns for AspectCrop.
# Usage: make_icon.sh <output.icns>
# Renders a crop-frame glyph at several sizes via a tiny Swift program, then
# packs them with iconutil.
#
set -euo pipefail
cd "$(dirname "$0")"

OUT="${1:-AppIcon.icns}"
WORK="$(mktemp -d)"
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"

RENDER_SWIFT="$WORK/render.swift"
cat > "$RENDER_SWIFT" <<'SWIFT'
import AppKit

func makeIcon(size: Int, path: String) {
    let s = CGFloat(size)
    let img = NSImage(size: NSSize(width: s, height: s))
    img.lockFocus()
    let ctx = NSGraphicsContext.current!.cgContext

    // Rounded-rect background gradient (blue -> indigo).
    let inset = s * 0.06
    let rect = CGRect(x: inset, y: inset, width: s - 2*inset, height: s - 2*inset)
    let radius = s * 0.22
    let bg = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(bg); ctx.clip()
    let colors = [NSColor(calibratedRed: 0.29, green: 0.45, blue: 0.98, alpha: 1).cgColor,
                  NSColor(calibratedRed: 0.42, green: 0.30, blue: 0.90, alpha: 1).cgColor] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    ctx.restoreGState()

    // Crop marks (two overlapping L-brackets) in white.
    ctx.setStrokeColor(NSColor.white.cgColor)
    let lw = max(2, s * 0.06)
    ctx.setLineWidth(lw)
    ctx.setLineCap(.square)

    let m = s * 0.30   // margin of the crop frame
    let arm = s * 0.20 // length of each bracket arm
    // Top-left bracket
    ctx.move(to: CGPoint(x: m, y: s - m - arm)); ctx.addLine(to: CGPoint(x: m, y: s - m)); ctx.addLine(to: CGPoint(x: m + arm, y: s - m))
    // Bottom-right bracket
    ctx.move(to: CGPoint(x: s - m, y: m + arm)); ctx.addLine(to: CGPoint(x: s - m, y: m)); ctx.addLine(to: CGPoint(x: s - m - arm, y: m))
    ctx.strokePath()

    // Thin full frame
    ctx.setLineWidth(max(1, s * 0.02))
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.7).cgColor)
    ctx.stroke(CGRect(x: m, y: m, width: s - 2*m, height: s - 2*m))

    img.unlockFocus()

    guard let tiff = img.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: URL(fileURLWithPath: path))
}

// (size, filename) pairs required by iconutil.
let specs: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
]
let dir = CommandLine.arguments[1]
for (sz, name) in specs { makeIcon(size: sz, path: "\(dir)/\(name)") }
SWIFT

xcrun swiftc -O -framework AppKit "$RENDER_SWIFT" -o "$WORK/render" 2>/dev/null
"$WORK/render" "$ICONSET"

iconutil -c icns "$ICONSET" -o "$OUT"
rm -rf "$WORK"
echo "   icon written to $OUT"
