#!/usr/bin/env python3
"""Generates AppIcon.icns on macOS using CoreGraphics (via swift) matching the Android app icon."""

import os
import shutil
import subprocess
import sys
import tempfile

SWIFT_RENDERER = r"""
import AppKit
import Foundation

let args = CommandLine.arguments
guard args.count == 3, let px = Int(args[1]) else {
    fputs("Usage: render <size> <output.png>\n", stderr)
    exit(1)
}
let size = CGFloat(px)
let outURL = URL(fileURLWithPath: args[2])

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: px,
    pixelsHigh: px,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    exit(1)
}
rep.size = NSSize(width: size, height: size)

NSGraphicsContext.saveGraphicsState()
guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
NSGraphicsContext.current = ctx
let cg = ctx.cgContext

// Inset macOS icon canvas slightly with a rounded squircle matching #1E3A5F.
let inset = size * 0.08
let cardRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let radius = cardRect.width * 0.225
let bgPath = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
cg.setFillColor(NSColor(srgbRed: 0x1e / 255.0, green: 0x3a / 255.0, blue: 0x5f / 255.0, alpha: 1.0).cgColor)
cg.addPath(bgPath)
cg.fillPath()

// Map Android's 108x108 printer icon coordinates (y-down) into CoreGraphics (y-up).
let scale = cardRect.width / 108.0
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: cardRect.minX + x * scale, y: cardRect.maxY - y * scale)
}

cg.setFillColor(NSColor.white.cgColor)

// Top paper tray: (30, 18) to (78, 34)
let topTray = CGRect(
    x: cardRect.minX + 30 * scale,
    y: cardRect.maxY - 34 * scale,
    width: 48 * scale,
    height: 16 * scale
)
cg.fill(topTray)

// Printer body: rounded rect (14, 38) to (94, 70), radius 10
let bodyRect = CGRect(
    x: cardRect.minX + 14 * scale,
    y: cardRect.maxY - 70 * scale,
    width: 80 * scale,
    height: 32 * scale
)
cg.addPath(CGPath(roundedRect: bodyRect, cornerWidth: 10 * scale, cornerHeight: 10 * scale, transform: nil))
cg.fillPath()

// Bottom paper outline: (28, 56) to (80, 88)
let paperOuter = CGRect(
    x: cardRect.minX + 28 * scale,
    y: cardRect.maxY - 88 * scale,
    width: 52 * scale,
    height: 32 * scale
)
cg.fill(paperOuter)

// Inner cutout on bottom paper: (36, 62) to (72, 80)
cg.setFillColor(NSColor(srgbRed: 0x1e / 255.0, green: 0x3a / 255.0, blue: 0x5f / 255.0, alpha: 1.0).cgColor)
let paperInner = CGRect(
    x: cardRect.minX + 36 * scale,
    y: cardRect.maxY - 80 * scale,
    width: 36 * scale,
    height: 18 * scale
)
cg.fill(paperInner)

// Status LED dot at (82, 50), radius 4
let dotCenter = pt(82, 50)
let dotRadius = 4 * scale
cg.fillEllipse(in: CGRect(
    x: dotCenter.x - dotRadius,
    y: dotCenter.y - dotRadius,
    width: dotRadius * 2,
    height: dotRadius * 2
))

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: outURL)
"""

ICONSET_SPECS = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit("Usage: generate_icon.py <output.icns>")
    output_path = os.path.abspath(sys.argv[1])
    os.makedirs(os.path.dirname(output_path), exist_ok=True)

    work_dir = tempfile.mkdtemp(prefix="ipp-oidc-icon-")
    try:
        swift_src = os.path.join(work_dir, "render.swift")
        renderer_bin = os.path.join(work_dir, "render")
        with open(swift_src, "w", encoding="utf-8") as fh:
            fh.write(SWIFT_RENDERER)
        subprocess.run(["swiftc", "-O", swift_src, "-o", renderer_bin], check=True)

        iconset_dir = os.path.join(work_dir, "AppIcon.iconset")
        os.makedirs(iconset_dir, exist_ok=True)
        for filename, size in ICONSET_SPECS:
            subprocess.run(
                [renderer_bin, str(size), os.path.join(iconset_dir, filename)],
                check=True,
            )

        subprocess.run(
            ["iconutil", "-c", "icns", iconset_dir, "-o", output_path],
            check=True,
        )
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
