// Renders Resources/AppIcon.icns source PNG: black squircle with a white waveform.
import AppKit

let size: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let inset: CGFloat = 100
let rect = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let bg = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(calibratedWhite: 0.16, alpha: 1), ending: NSColor(calibratedWhite: 0.03, alpha: 1))!
    .draw(in: bg, angle: -90)
NSColor(calibratedWhite: 1, alpha: 0.12).setStroke()
bg.lineWidth = 6
bg.stroke()
let heights: [CGFloat] = [0.18, 0.34, 0.58, 0.82, 0.52, 0.70, 0.40, 0.24, 0.14]
let barW: CGFloat = 46, gap: CGFloat = 30
let total = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
var x = (size - total) / 2
NSColor.white.setFill()
for h in heights {
    let bh = h * 520
    NSBezierPath(roundedRect: NSRect(x: x, y: (size - bh) / 2, width: barW, height: bh), xRadius: barW / 2, yRadius: barW / 2).fill()
    x += barW + gap
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
