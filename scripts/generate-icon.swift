import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else {
    fatalError("Usage: generate-icon.swift OUTPUT.png")
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let dimension = 1024
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: dimension,
    pixelsHigh: dimension,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
bitmap.size = NSSize(width: dimension, height: dimension)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSGraphicsContext.current?.imageInterpolation = .high

let bounds = NSRect(x: 0, y: 0, width: dimension, height: dimension)
let iconShape = NSBezierPath(roundedRect: bounds.insetBy(dx: 22, dy: 22), xRadius: 218, yRadius: 218)
let background = NSGradient(colors: [
    NSColor(calibratedRed: 0.105, green: 0.16, blue: 0.22, alpha: 1),
    NSColor(calibratedRed: 0.025, green: 0.055, blue: 0.09, alpha: 1)
])!
background.draw(in: iconShape, angle: -45)

let innerShape = NSBezierPath(roundedRect: bounds.insetBy(dx: 23, dy: 23), xRadius: 217, yRadius: 217)
NSColor(calibratedWhite: 1, alpha: 0.09).setStroke()
innerShape.lineWidth = 3
innerShape.stroke()

let bars: [CGFloat] = [
    70, 102, 148, 218, 292, 368, 300, 228, 170, 124,
    168, 236, 310, 356, 284, 208, 152, 106, 72
]
let barWidth: CGFloat = 42
let barSpacing: CGFloat = 35
let firstBarX = (CGFloat(dimension) - CGFloat(bars.count - 1) * barSpacing - barWidth) / 2
let waveGradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.31, green: 0.86, blue: 0.91, alpha: 1),
    NSColor(calibratedRed: 0.45, green: 0.96, blue: 0.65, alpha: 1)
])!

for (index, height) in bars.enumerated() {
    let x = firstBarX + CGFloat(index) * barSpacing
    let rect = NSRect(x: x, y: (CGFloat(dimension) - height) / 2, width: barWidth, height: height)
    let bar = NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2)
    waveGradient.draw(in: bar, angle: 90)
}

let png = bitmap.representation(using: .png, properties: [:])!
try png.write(to: outputURL, options: .atomic)
NSGraphicsContext.restoreGraphicsState()
