// Renders the app icon (1024 px PNG): a speech bubble with three dots in the people's colours.
// Usage: swift scripts/make-icon.swift <out.png>
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Squircle-ish background on the macOS icon grid (824 pt inside 1024).
let inset: CGFloat = 100
let bgRect = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let bg = NSBezierPath(roundedRect: bgRect, xRadius: 185, yRadius: 185)
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
shadow.shadowBlurRadius = 28
shadow.shadowOffset = NSSize(width: 0, height: -12)
NSGraphicsContext.saveGraphicsState()
shadow.set()
color(0x2A2C6B).setFill()
bg.fill()
NSGraphicsContext.restoreGraphicsState()
NSGradient(colors: [color(0x5B47D6), color(0x2B2E72)])!.draw(in: bg, angle: -70)

// Soft highlight at the top.
NSGraphicsContext.saveGraphicsState()
bg.addClip()
NSGradient(colors: [NSColor.white.withAlphaComponent(0.18), NSColor.white.withAlphaComponent(0)])!
    .draw(in: NSRect(x: inset, y: size / 2, width: size - 2 * inset, height: size / 2 - inset), angle: -90)
NSGraphicsContext.restoreGraphicsState()

// The speech bubble.
let bubbleRect = NSRect(x: 235, y: 330, width: 554, height: 390)
let bubble = NSBezierPath(roundedRect: bubbleRect, xRadius: 150, yRadius: 150)
let tail = NSBezierPath()
tail.move(to: NSPoint(x: 330, y: 372))
tail.curve(to: NSPoint(x: 268, y: 248), controlPoint1: NSPoint(x: 330, y: 310), controlPoint2: NSPoint(x: 305, y: 268))
tail.curve(to: NSPoint(x: 450, y: 345), controlPoint1: NSPoint(x: 350, y: 262), controlPoint2: NSPoint(x: 420, y: 300))
tail.close()
bubble.append(tail)
NSGraphicsContext.saveGraphicsState()
let bubbleShadow = NSShadow()
bubbleShadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
bubbleShadow.shadowBlurRadius = 20
bubbleShadow.shadowOffset = NSSize(width: 0, height: -8)
bubbleShadow.set()
NSColor.white.setFill()
bubble.fill()
NSGraphicsContext.restoreGraphicsState()

// Three dots: owner, Claude, Gemini.
let dots: [UInt32] = [0x2E9E6B, 0xD97757, 0x4C6EF5]
let r: CGFloat = 52
for (i, hex) in dots.enumerated() {
    let cx = bubbleRect.midX + CGFloat(i - 1) * 150
    let cy = bubbleRect.midY
    let dot = NSBezierPath(ovalIn: NSRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
    NSGradient(colors: [color(hex), color(hex, 0.85)])!.draw(in: dot, angle: -90)
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print(out)
