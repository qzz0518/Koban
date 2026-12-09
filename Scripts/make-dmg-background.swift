#!/usr/bin/env swift
// Draws the Finder backdrop for the disk image: a pale sheet and a koban coin
// tossed from the app to the Applications folder, which is the whole
// instruction. No source artwork and no text: generating the picture keeps a
// binary nobody can diff out of the review.
//
// The canvas is 1320 x 800 pixels presented as 660 x 400 points, so the image
// is a 2x asset and stays sharp on Retina displays. Finder reads the point size
// from the PNG's DPI, which `bitmap.size` writes. Only the top 372 pt are ever
// seen: make-dmg.sh sizes the window 660 x 400 including its title bar, and
// places the two icons at (195, 176) and (456, 176).
//
//   swift Scripts/make-dmg-background.swift Resources/DMG/background.png
import AppKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    fputs("usage: make-dmg-background.swift <output.png>\n", stderr)
    exit(2)
}
let outputURL = URL(fileURLWithPath: arguments[1])
let pointSize = NSSize(width: 660, height: 400)
let scale = 2

guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(pointSize.width) * scale,
    pixelsHigh: Int(pointSize.height) * scale,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("cannot create the disk image canvas\n", stderr)
    exit(1)
}
// Declared before the context is derived, otherwise one unit maps to one
// pixel and every coordinate below lands at half scale.
bitmap.size = pointSize

guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
    fputs("cannot create the disk image drawing context\n", stderr)
    exit(1)
}

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high

// A white sheet warming slightly towards the bottom. Finder draws icon labels
// in black whatever the picture, so the sheet stays light.
NSGradient(starting: color(0xFFFFFF), ending: color(0xF6F1E4))!
    .draw(in: NSRect(origin: .zero, size: pointSize), angle: -90)

// The lane between the icons, in drawing space (y grows upward from the bottom
// of the 400 pt canvas; the icons' centres sit 176 pt from the top).
let lane = pointSize.height - 176

/// The coin from the app icon: a gold oval with three engraved bars, lit from above.
func coin(at center: NSPoint, width: CGFloat, tilt: CGFloat, alpha: CGFloat) {
    let height = width * 0.8
    NSGraphicsContext.saveGraphicsState()
    let turn = NSAffineTransform()
    turn.translateX(by: center.x, yBy: center.y)
    turn.rotate(byDegrees: tilt)
    turn.concat()
    context.cgContext.setAlpha(alpha)
    context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)

    let body = NSRect(x: -width / 2, y: -height / 2, width: width, height: height)
    let shadow = NSShadow()
    shadow.shadowColor = color(0x8A5A00, alpha: 0.28)
    shadow.shadowBlurRadius = width * 0.22
    shadow.shadowOffset = NSSize(width: 0, height: -width * 0.1)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    // The darker rim that shows under the face gives the coin its thickness.
    color(0xDB9204).setFill()
    NSBezierPath(ovalIn: body.offsetBy(dx: 0, dy: -width * 0.055)).fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(starting: color(0xFFE04D), ending: color(0xF9B90A))!.draw(in: NSBezierPath(ovalIn: body), angle: -90)

    color(0xDB9204).setStroke()
    for (offset, length) in [(0.22, 0.44), (0, 0.56), (-0.22, 0.44)] as [(CGFloat, CGFloat)] {
        let bar = NSBezierPath()
        bar.move(to: NSPoint(x: -width * length / 2, y: height * offset))
        bar.line(to: NSPoint(x: width * length / 2, y: height * offset))
        bar.lineWidth = width * 0.055
        bar.lineCapStyle = .round
        bar.stroke()
    }

    context.cgContext.endTransparencyLayer()
    NSGraphicsContext.restoreGraphicsState()
}

/// A four-point glint.
func glint(at center: NSPoint, radius: CGFloat, alpha: CGFloat) {
    let star = NSBezierPath()
    for step in 0..<8 {
        let reach = step.isMultiple(of: 2) ? radius : radius * 0.28
        let angle = CGFloat(step) * .pi / 4
        let point = NSPoint(x: center.x + cos(angle) * reach, y: center.y + sin(angle) * reach)
        step == 0 ? star.move(to: point) : star.line(to: point)
    }
    star.close()
    color(0xF2B705, alpha: alpha).setFill()
    star.fill()
}

// The toss: one coin seen five times along its arc, small and faint where it
// leaves the app, full size where it lands, turning as it goes.
let from: CGFloat = 268, to: CGFloat = 384, peak: CGFloat = 34
for step in 0..<5 {
    let progress = CGFloat(step) / 4
    let x = from + (to - from) * progress
    let rise = peak * (1 - pow(progress * 2 - 1, 2))
    coin(
        at: NSPoint(x: x, y: lane + rise),
        width: 20 + 13 * progress,
        tilt: 28 - 56 * progress,
        alpha: 0.4 + 0.6 * progress
    )
}
glint(at: NSPoint(x: 299, y: lane + 58), radius: 5, alpha: 0.55)
glint(at: NSPoint(x: 354, y: lane + 64), radius: 7, alpha: 0.8)
glint(at: NSPoint(x: 368, y: lane - 27), radius: 4, alpha: 0.5)

NSGraphicsContext.restoreGraphicsState()

guard let png = bitmap.representation(using: .png, properties: [:]) else {
    fputs("cannot encode the disk image background\n", stderr)
    exit(1)
}
try png.write(to: outputURL, options: .atomic)
print("wrote \(outputURL.path) (\(bitmap.pixelsWide)x\(bitmap.pixelsHigh) px, \(Int(pointSize.width))x\(Int(pointSize.height)) pt)")
