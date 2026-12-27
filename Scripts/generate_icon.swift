import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift generate_icon.swift <output.png>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]
let size: CGFloat = 1024

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(size),
    pixelsHigh: Int(size),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let rect = NSRect(x: 0, y: 0, width: size, height: size)
let pad: CGFloat = 76
let cardRect = rect.insetBy(dx: pad, dy: pad)
let cornerRadius: CGFloat = 196

// Outer dark squircle
let bgPath = NSBezierPath(roundedRect: cardRect, xRadius: cornerRadius, yRadius: cornerRadius)
let bgGrad = NSGradient(colors: [
    NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.18, alpha: 1.0),
    NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
])!
bgGrad.draw(in: bgPath, angle: -65)

// Subtle top-left cyan/indigo glow
let glowPath = NSBezierPath(roundedRect: cardRect, xRadius: cornerRadius, yRadius: cornerRadius)
NSGraphicsContext.saveGraphicsState()
glowPath.addClip()
let glow = NSGradient(colors: [
    NSColor(calibratedRed: 0.28, green: 0.80, blue: 0.92, alpha: 0.24),
    NSColor(calibratedRed: 0.45, green: 0.54, blue: 0.98, alpha: 0.0)
])!
glow.draw(fromCenter: NSPoint(x: size * 0.28, y: size * 0.78), radius: 20, toCenter: NSPoint(x: size * 0.45, y: size * 0.55), radius: 520, options: [])
NSGraphicsContext.restoreGraphicsState()

// Crisp glass rim
NSColor(calibratedWhite: 1.0, alpha: 0.16).setStroke()
bgPath.lineWidth = 8
bgPath.stroke()

// 4 modular tiles inside the box (Swiss-army-knife modules motif)
let gridSize: CGFloat = 460
let gap: CGFloat = 42
let tileSize: CGFloat = (gridSize - gap) / 2
let startX = (size - gridSize) / 2
let startY = (size - gridSize) / 2

let tiles: [(CGFloat, CGFloat, NSColor, NSColor)] = [
    (startX, startY + tileSize + gap,
     NSColor(calibratedRed: 0.24, green: 0.82, blue: 0.94, alpha: 1.0),
     NSColor(calibratedRed: 0.14, green: 0.56, blue: 0.86, alpha: 1.0)),
    (startX + tileSize + gap, startY + tileSize + gap,
     NSColor(calibratedRed: 0.30, green: 0.86, blue: 0.58, alpha: 1.0),
     NSColor(calibratedRed: 0.14, green: 0.64, blue: 0.44, alpha: 1.0)),
    (startX, startY,
     NSColor(calibratedRed: 0.48, green: 0.56, blue: 1.0, alpha: 1.0),
     NSColor(calibratedRed: 0.32, green: 0.36, blue: 0.88, alpha: 1.0)),
    (startX + tileSize + gap, startY,
     NSColor(calibratedRed: 0.78, green: 0.48, blue: 0.98, alpha: 1.0),
     NSColor(calibratedRed: 0.54, green: 0.28, blue: 0.84, alpha: 1.0))
]

for (x, y, c1, c2) in tiles {
    let tRect = NSRect(x: x, y: y, width: tileSize, height: tileSize)
    let tPath = NSBezierPath(roundedRect: tRect, xRadius: 48, yRadius: 48)
    let g = NSGradient(colors: [c1, c2])!
    g.draw(in: tPath, angle: -45)
    NSColor(calibratedWhite: 1.0, alpha: 0.28).setStroke()
    tPath.lineWidth = 4
    tPath.stroke()
}

NSGraphicsContext.restoreGraphicsState()

if let pngData = rep.representation(using: .png, properties: [:]) {
    try pngData.write(to: URL(fileURLWithPath: outputPath))
} else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
