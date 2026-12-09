import AppKit
import KobanCore
import SwiftUI

/// What the lucky cat feels about the watchlist.
enum MascotMood: String, CaseIterable {
    case neutral, happy, worried, sleepy
}

/// Static bitmap cache for the mascot's ears + head so blinking, coin flips, and eye tracking
/// never re-rasterize paths or touch SwiftUI `Canvas` / Metal.
@MainActor
private enum MascotHeadCache {
    struct Key: Hashable {
        let sizeTenths: Int
        let scaleHalf: UInt8
    }

    private static var images: [Key: CGImage] = [:]
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    static func image(size s: CGFloat, scale: CGFloat) -> CGImage? {
        guard s > 0 else { return nil }
        let clampedScale = max(1, min(4, scale))
        let key = Key(sizeTenths: Int((s * 10).rounded()), scaleHalf: UInt8((clampedScale * 2).rounded()))
        if let hit = images[key] { return hit }

        let px = max(2, Int(ceil(s * clampedScale)))
        guard let ctx = CGContext(
            data: nil,
            width: px,
            height: px,
            bitsPerComponent: 8,
            bytesPerRow: px * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        // Flip so MascotGeometry coordinates (top-left origin) map directly.
        ctx.translateBy(x: 0, y: CGFloat(px))
        ctx.scaleBy(x: clampedScale, y: -clampedScale)

        let cream = NSColor(hex: 0xFDF6F3).cgColor
        let shade = NSColor(hex: 0xF0E0DA).cgColor
        let pink = NSColor(hex: 0xF3A397).cgColor
        let edge = NSColor(hex: 0x6B5240, alpha: 0.22).cgColor
        let strokeW = max(0.5, s * 0.012)

        for mirrored in [false, true] {
            let ear = MascotGeometry.ear(s, mirrored: mirrored).cgPath
            ctx.addPath(ear)
            ctx.setFillColor(cream)
            ctx.fillPath()
            ctx.addPath(ear)
            ctx.setStrokeColor(edge)
            ctx.setLineWidth(strokeW)
            ctx.strokePath()

            ctx.addPath(MascotGeometry.innerEar(s, mirrored: mirrored).cgPath)
            ctx.setFillColor(pink)
            ctx.fillPath()
        }

        let head = MascotGeometry.head(s).cgPath
        ctx.saveGState()
        ctx.addPath(head)
        ctx.clip()
        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [cream, cream, shade] as CFArray,
            locations: [0, 0.5, 1]
        ) {
            let center = CGPoint(x: 0.5 * s, y: 0.56 * s)
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: 0.66 * s, options: [.drawsAfterEndLocation])
        }
        ctx.restoreGState()

        ctx.addPath(head)
        ctx.setStrokeColor(edge)
        ctx.setLineWidth(strokeW)
        ctx.strokePath()

        guard let img = ctx.makeImage() else { return nil }
        if images.count > 32 { images.removeAll(keepingCapacity: true) }
        images[key] = img
        return img
    }
}

/// The app icon's lucky cat, drawn live: cream head, pink-lined ears, slanted pill eyes, a gold koban on the forehead.
/// All geometry is in a unit square so it reads the same at 20 pt and at 120 pt.
struct MascotView: View {
    var mood: MascotMood = .neutral
    /// Fixed eye look (-1 … 1), used when `pointer` is nil (screenshots, gallery).
    var look: CGFloat = 0
    /// Optional live pointer tracker; read only by `MascotEyes` so mouse movement never re-renders the head or header.
    var pointer: PointerTracker?
    /// Bump to flip the coin once.
    var flip = 0
    /// Blink now and then. Off for still renders (share cards, settings thumbnails).
    var blinks = true

    var body: some View {
        GeometryReader { geometry in
            let s = min(geometry.size.width, geometry.size.height)
            ZStack(alignment: .topLeading) {
                MascotHead(size: s)
                    .frame(width: s, height: s)
                MascotEyes(size: s, mood: mood, fixedLook: look, pointer: pointer, blinks: blinks)
                MascotCoin(size: s, flip: flip)
            }
            .frame(width: s, height: s)
            .rotationEffect(.degrees(mood == .worried ? -7 : 0), anchor: .bottom)
            .animation(Motion.spring, value: mood)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// Isolated eyes subview: only this tiny pair of shapes re-evaluates on blink or pointer motion.
private struct MascotEyes: View {
    let size: CGFloat
    let mood: MascotMood
    let fixedLook: CGFloat
    let pointer: PointerTracker?
    let blinks: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blinking = false

    private static let ink = Color(nsColor: NSColor(hex: 0x231D1C))

    var body: some View {
        let s = size
        let travel = (pointer?.x ?? fixedLook) * 0.028 * s
        ZStack(alignment: .topLeading) {
            switch mood {
            case .happy:
                HappyEye()
                    .stroke(Self.ink, style: StrokeStyle(lineWidth: 0.034 * s, lineCap: .round))
                    .frame(width: 0.10 * s, height: 0.055 * s)
                    .position(x: 0.42 * s + travel, y: 0.68 * s)
                HappyEye()
                    .stroke(Self.ink, style: StrokeStyle(lineWidth: 0.034 * s, lineCap: .round))
                    .frame(width: 0.10 * s, height: 0.055 * s)
                    .position(x: 0.60 * s + travel, y: 0.65 * s)
            case .sleepy:
                Capsule()
                    .fill(Self.ink)
                    .frame(width: 0.10 * s, height: 0.03 * s)
                    .rotationEffect(.degrees(-12))
                    .position(x: 0.42 * s + travel, y: 0.71 * s)
                Capsule()
                    .fill(Self.ink)
                    .frame(width: 0.10 * s, height: 0.03 * s)
                    .rotationEffect(.degrees(-12))
                    .position(x: 0.60 * s + travel, y: 0.68 * s)
            case .neutral, .worried:
                let yOff = mood == .worried ? 0.02 * s : 0
                Capsule()
                    .fill(Self.ink)
                    .frame(width: 0.076 * s, height: 0.18 * s)
                    .scaleEffect(x: 1, y: blinking ? 0.12 : 1, anchor: .center)
                    .rotationEffect(.degrees(mood == .worried ? 24 : -33))
                    .position(x: 0.43 * s + travel, y: 0.68 * s + yOff)
                Capsule()
                    .fill(Self.ink)
                    .frame(width: 0.076 * s, height: 0.18 * s)
                    .scaleEffect(x: 1, y: blinking ? 0.12 : 1, anchor: .center)
                    .rotationEffect(.degrees(mood == .worried ? -24 : -33))
                    .position(x: 0.59 * s + travel, y: 0.645 * s + yOff)
            }
        }
        .frame(width: s, height: s)
        .task(id: blinks) {
            guard blinks, !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double.random(in: 4...7)))
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.06)) { blinking = true }
                try? await Task.sleep(for: .milliseconds(110))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.09)) { blinking = false }
            }
        }
    }
}

/// Isolated forehead coin: only animates when `flip` bumps.
private struct MascotCoin: View {
    let size: CGFloat
    let flip: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var coinTurn = 0.0
    @State private var sweep = -1.0

    private static let coinShadow = Color(nsColor: NSColor(hex: 0xD98E0B))
    private static let coinTop = Color(nsColor: NSColor(hex: 0xFFE15A))
    private static let coinBottom = Color(nsColor: NSColor(hex: 0xF7BA16))
    private static let coinLine = Color(nsColor: NSColor(hex: 0xE2900E))

    var body: some View {
        let s = size
        let width = 0.31 * s, height = 0.235 * s
        ZStack {
            Ellipse()
                .fill(Self.coinShadow)
                .offset(y: 0.026 * s)
            Ellipse()
                .fill(LinearGradient(colors: [Self.coinTop, Self.coinBottom], startPoint: .top, endPoint: .bottom))
            VStack(spacing: 0.024 * s) {
                Capsule().fill(Self.coinLine).frame(width: width * 0.42, height: max(0.6, 0.018 * s))
                Capsule().fill(Self.coinLine).frame(width: width * 0.50, height: max(0.6, 0.018 * s))
                Capsule().fill(Self.coinLine).frame(width: width * 0.42, height: max(0.6, 0.018 * s))
            }
            if abs(sweep) < 1 {
                LinearGradient(colors: [.clear, .white.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width * 0.45)
                    .offset(x: sweep * width)
                    .mask(Ellipse())
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect)
        .rotation3DEffect(.degrees(coinTurn), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
        .position(x: 0.5 * s, y: 0.345 * s)
        .onChange(of: flip) {
            guard !reduceMotion else { return }
            sweep = -1
            withAnimation(.easeInOut(duration: 0.45)) {
                coinTurn += 360
                sweep = 1
            }
        }
    }
}

/// An upside-down U: the arched eye of a pleased cat.
private struct HappyEye: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY), control: CGPoint(x: rect.midX, y: rect.minY - rect.height * 0.9))
        return path
    }
}

/// Ears and head, drawn once into a cached CGImage per (size, scale) — zero SwiftUI `Canvas`.
private struct MascotHead: View {
    let size: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let cg = MascotHeadCache.image(size: size, scale: displayScale) {
            Image(decorative: cg, scale: displayScale)
                .resizable()
                .interpolation(.high)
        }
    }
}

enum MascotGeometry {
    /// A wide, low loaf, like the icon's: broader than tall, flat at the base.
    static func head(_ s: CGFloat) -> Path {
        var path = Path()
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        path.move(to: p(0.50, 0.34))
        path.addCurve(to: p(0.98, 0.70), control1: p(0.84, 0.34), control2: p(0.98, 0.50))
        path.addCurve(to: p(0.76, 0.965), control1: p(0.98, 0.90), control2: p(0.90, 0.965))
        path.addLine(to: p(0.24, 0.965))
        path.addCurve(to: p(0.02, 0.70), control1: p(0.10, 0.965), control2: p(0.02, 0.90))
        path.addCurve(to: p(0.50, 0.34), control1: p(0.02, 0.50), control2: p(0.16, 0.34))
        path.closeSubpath()
        return path
    }

    static func ear(_ s: CGFloat, mirrored: Bool) -> Path {
        var path = Path()
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (mirrored ? 1 - x : x) * s, y: y * s) }
        path.move(to: p(0.07, 0.56))
        path.addCurve(to: p(0.16, 0.22), control1: p(0.05, 0.42), control2: p(0.10, 0.28))
        path.addQuadCurve(to: p(0.24, 0.225), control: p(0.20, 0.17))
        path.addCurve(to: p(0.42, 0.38), control1: p(0.30, 0.27), control2: p(0.37, 0.32))
        path.closeSubpath()
        return path
    }

    static func innerEar(_ s: CGFloat, mirrored: Bool) -> Path {
        var path = Path()
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (mirrored ? 1 - x : x) * s, y: y * s) }
        path.move(to: p(0.12, 0.46))
        path.addCurve(to: p(0.175, 0.285), control1: p(0.12, 0.38), control2: p(0.15, 0.31))
        path.addQuadCurve(to: p(0.225, 0.29), control: p(0.20, 0.25))
        path.addCurve(to: p(0.34, 0.38), control1: p(0.27, 0.32), control2: p(0.31, 0.35))
        path.closeSubpath()
        return path
    }
}

/// The empty-menu-bar glyph: the cat's head in outline, ears and coin, drawn in the label colour.
struct MascotGlyph: View {
    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height)
            let line = max(1.1, s / 13)
            context.translateBy(x: (size.width - s) / 2, y: (size.height - s) / 2)
            context.stroke(MascotGeometry.head(s), with: .foreground, lineWidth: line)
            // Ears are drawn only where they rise above the head.
            context.clip(to: MascotGeometry.head(s), options: .inverse)
            for mirrored in [false, true] {
                context.stroke(MascotGeometry.ear(s, mirrored: mirrored), with: .foreground, style: StrokeStyle(lineWidth: line, lineJoin: .round))
            }
        }
        .overlay {
            GeometryReader { geometry in
                let s = min(geometry.size.width, geometry.size.height)
                Ellipse()
                    .frame(width: 0.34 * s, height: 0.25 * s)
                    .position(x: geometry.size.width / 2, y: (geometry.size.height - s) / 2 + 0.35 * s)
            }
        }
        .accessibilityLabel("Koban")
    }
}
