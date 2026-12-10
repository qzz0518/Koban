import AppKit
import CoreText
import KobanCore
import SwiftUI

/// Every colour the interface chooses, defined once, each designed for both appearances.
enum Palette {
    static func dynamicNS(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> NSColor {
        let lightColor = NSColor(hex: light, alpha: alpha)
        let darkColor = NSColor(hex: dark, alpha: alpha)
        return NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]).map { $0 == .darkAqua || $0 == .vibrantDark } ?? false
            return isDark ? darkColor : lightColor
        }
    }

    static func dynamic(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> Color {
        Color(nsColor: dynamicNS(light: light, dark: dark, alpha: alpha))
    }

    /// Koban gold: a rare metal. Active converter cell, pinned markers, focus, the mascot's coin.
    static let nsGold = dynamicNS(light: 0xC98A0C, dark: 0xF0B429)
    static let nsChampagne = dynamicNS(light: 0xE9C46A, dark: 0xF8E2A0)
    /// Rise and fall, tuned per appearance so both stay legible.
    static let nsEmerald = dynamicNS(light: 0x0C9A64, dark: 0x3DD68C)
    static let nsCoral = dynamicNS(light: 0xE0463E, dark: 0xFF7A6B)
    static let nsFlat = dynamicNS(light: 0x8A8478, dark: 0x9C958A)

    static let gold = Color(nsColor: nsGold)
    static let champagne = Color(nsColor: nsChampagne)
    static let emerald = Color(nsColor: nsEmerald)
    static let coral = Color(nsColor: nsCoral)
    static let flat = Color(nsColor: nsFlat)

    /// The panel shell: warm washi white, warm obsidian.
    static let shell = dynamic(light: 0xF7F3EC, dark: 0x1B1917)
    /// One step in from the shell: trays and cards.
    static let tray = dynamic(light: 0x000000, dark: 0xFFFFFF, alpha: 1)
    static let hairline = dynamic(light: 0x000000, dark: 0xFFFFFF)

    /// The settings window: soft warm white / navy charcoal, cards a step apart.
    static let window = dynamic(light: 0xF6F5F2, dark: 0x101218)
    static let card = dynamic(light: 0xEBE9E4, dark: 0x181B22)
    static let sidebarSelection = dynamic(light: 0xE4E1DB, dark: 0x1F232C)

    /// The brand green of the icon, for tiles and share cards.
    static let brandTop = Color(nsColor: NSColor(hex: 0x4BE38A))
    static let brandBottom = Color(nsColor: NSColor(hex: 0x1FC26A))
}

/// Pre-resolved RGBA + CGColor pair for zero-ColorSync, zero-allocation hot-path rendering.
struct ResolvedColor: Equatable {
    let rgba: UInt32
    let cgColor: CGColor
    let nsColor: NSColor

    init(hex: UInt32, alpha: CGFloat = 1) {
        let r = (hex >> 16) & 0xFF
        let g = (hex >> 8) & 0xFF
        let b = hex & 0xFF
        let a = UInt32(max(0, min(255, (alpha * 255).rounded())))
        self.rgba = (r << 24) | (g << 16) | (b << 8) | a
        let ns = NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: alpha)
        self.nsColor = ns
        self.cgColor = ns.cgColor
    }

    init(nsColor: NSColor) {
        let srgb = nsColor.usingColorSpace(.sRGB) ?? nsColor
        let r = UInt32(max(0, min(255, (srgb.redComponent * 255).rounded())))
        let g = UInt32(max(0, min(255, (srgb.greenComponent * 255).rounded())))
        let b = UInt32(max(0, min(255, (srgb.blueComponent * 255).rounded())))
        let a = UInt32(max(0, min(255, (srgb.alphaComponent * 255).rounded())))
        self.rgba = (r << 24) | (g << 16) | (b << 8) | a
        self.nsColor = srgb
        self.cgColor = srgb.cgColor
    }

    static func == (lhs: ResolvedColor, rhs: ResolvedColor) -> Bool {
        lhs.rgba == rhs.rgba
    }
}

/// Static pre-resolved colour palette for both appearances — zero `performAsCurrentDrawingAppearance`
/// and zero `usingColorSpace(.sRGB)` during quote ticks!
@MainActor
enum ThemeColors {
    struct Set {
        let label: ResolvedColor
        let secondary: ResolvedColor
        let tertiary: ResolvedColor
        let emerald: ResolvedColor
        let coral: ResolvedColor
        let flat: ResolvedColor
        let gold: ResolvedColor
        let menuPrimary: ResolvedColor
        let menuSecondary: ResolvedColor
        let emeraldPillBg: CGColor
        let coralPillBg: CGColor
        let flatPillBg: CGColor
        let emeraldSparkTop: CGColor
        let coralSparkTop: CGColor
        let flatSparkTop: CGColor
        let refLine: CGColor
        let gridLine: CGColor
        let captionBg: CGColor
        let clear: CGColor

        func trend(_ change: Double, redUp: Bool) -> ResolvedColor {
            if change == 0 || !change.isFinite { return flat }
            return (change > 0) != redUp ? emerald : coral
        }

        func trendPillBg(_ change: Double, redUp: Bool) -> CGColor {
            if change == 0 || !change.isFinite { return flatPillBg }
            return (change > 0) != redUp ? emeraldPillBg : coralPillBg
        }

        func trendSparkTop(_ change: Double, redUp: Bool) -> CGColor {
            if change == 0 || !change.isFinite { return flatSparkTop }
            return (change > 0) != redUp ? emeraldSparkTop : coralSparkTop
        }
    }

    static let light: Set = makeSet(isDark: false)
    static let dark: Set = makeSet(isDark: true)

    @inline(__always)
    static func forAppearance(_ appearance: NSAppearance) -> Set {
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]).map { $0 == .darkAqua || $0 == .vibrantDark } ?? false
        return isDark ? dark : light
    }

    @inline(__always)
    static func forDark(_ isDark: Bool) -> Set { isDark ? dark : light }

    private static func makeSet(isDark: Bool) -> Set {
        let emerald = ResolvedColor(hex: isDark ? 0x3DD68C : 0x0C9A64)
        let coral = ResolvedColor(hex: isDark ? 0xFF7A6B : 0xE0463E)
        let flat = ResolvedColor(hex: isDark ? 0x9C958A : 0x8A8478)
        let gold = ResolvedColor(hex: isDark ? 0xF0B429 : 0xC98A0C)
        let label = ResolvedColor(hex: isDark ? 0xFFFFFF : 0x000000, alpha: isDark ? 0.85 : 0.85)
        let secondary = ResolvedColor(hex: isDark ? 0xFFFFFF : 0x000000, alpha: isDark ? 0.55 : 0.50)
        let tertiary = ResolvedColor(hex: isDark ? 0xFFFFFF : 0x000000, alpha: isDark ? 0.25 : 0.26)
        let menuPrimary = ResolvedColor(hex: isDark ? 0xFFFFFF : 0x000000, alpha: 1.0)
        let menuSecondary = ResolvedColor(hex: isDark ? 0xFFFFFF : 0x000000, alpha: isDark ? 0.60 : 0.55)
        return Set(
            label: label,
            secondary: secondary,
            tertiary: tertiary,
            emerald: emerald,
            coral: coral,
            flat: flat,
            gold: gold,
            menuPrimary: menuPrimary,
            menuSecondary: menuSecondary,
            emeraldPillBg: emerald.nsColor.withAlphaComponent(0.16).cgColor,
            coralPillBg: coral.nsColor.withAlphaComponent(0.16).cgColor,
            flatPillBg: flat.nsColor.withAlphaComponent(0.16).cgColor,
            emeraldSparkTop: emerald.nsColor.withAlphaComponent(0.12).cgColor,
            coralSparkTop: coral.nsColor.withAlphaComponent(0.12).cgColor,
            flatSparkTop: flat.nsColor.withAlphaComponent(0.12).cgColor,
            refLine: secondary.nsColor.withAlphaComponent(0.45).cgColor,
            gridLine: label.nsColor.withAlphaComponent(0.08).cgColor,
            captionBg: label.nsColor.withAlphaComponent(0.06).cgColor,
            clear: NSColor.clear.cgColor
        )
    }
}

/// Coalesces ALL live native view refreshes across the entire app into ONE single RunLoop pass
/// and ONE single `CATransaction` commit to WindowServer per tick (zero per-view `Task` allocations
/// and zero fragmented QuartzCore Mach IPC commits!).
@MainActor
protocol LiveRefreshable: AnyObject, Sendable {
    func performCoalescedRefresh()
}

@MainActor
final class LiveRefreshScheduler {
    static let shared = LiveRefreshScheduler()

    private struct WeakEntry {
        weak var target: (any LiveRefreshable)?
    }

    private var pending: [ObjectIdentifier: WeakEntry] = [:]
    private var scheduled = false

    func schedule(_ target: any LiveRefreshable) {
        pending[ObjectIdentifier(target)] = WeakEntry(target: target)
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [self] in
            flush()
        }
    }

    /// Thread-safe entry point for `withObservationTracking`'s `onChange` closure without allocating a Swift `Task`.
    nonisolated static func enqueue(_ target: any LiveRefreshable) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                shared.schedule(target)
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    shared.schedule(target)
                }
            }
        }
    }

    private func flush() {
        scheduled = false
        guard !pending.isEmpty else { return }
        let batch = pending
        pending.removeAll(keepingCapacity: true)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in batch.values {
            entry.target?.performCoalescedRefresh()
        }
        CATransaction.commit()
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    static let koban = Palette.gold
}

/// Rise and fall colours. The only place up/down colours are chosen.
struct Trend: Equatable {
    var redUp = false

    func color(_ change: Double) -> Color {
        if change == 0 || !change.isFinite { return Palette.flat }
        return (change > 0) != redUp ? Palette.emerald : Palette.coral
    }

    func nsColor(_ change: Double) -> NSColor {
        if change == 0 || !change.isFinite { return Palette.nsFlat }
        return (change > 0) != redUp ? Palette.nsEmerald : Palette.nsCoral
    }
}

extension EnvironmentValues {
    @Entry var trend = Trend()
    /// 价格精度 智能: see `PriceText.decimals(smart:)`.
    @Entry var smartPrices = true
}

extension Font {
    /// Prices: rounded, like the coin, with digits that keep their width.
    static func price(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
}

/// Cached NSFont / CTFont descriptors for rounded and standard monospaced-digit system fonts.
@MainActor
enum FontCache {
    struct Key: Hashable {
        let sizeTenths: Int
        let weightRaw: Int
        let rounded: Bool
        let monospacedDigits: Bool
    }

    private static var fonts: [Key: NSFont] = [:]

    static func font(size: CGFloat, weight: NSFont.Weight = .medium, rounded: Bool = true, monospacedDigits: Bool = true) -> NSFont {
        let key = Key(
            sizeTenths: Int((size * 10).rounded()),
            weightRaw: Int((weight.rawValue * 1000).rounded()),
            rounded: rounded,
            monospacedDigits: monospacedDigits
        )
        if let cached = fonts[key] { return cached }
        let base = monospacedDigits
            ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        let resolved: NSFont
        if rounded, let descriptor = base.fontDescriptor.withDesign(.rounded) {
            if monospacedDigits {
                let monoDesc = descriptor.addingAttributes([
                    .featureSettings: [[
                        NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                        NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
                    ]],
                ])
                resolved = NSFont(descriptor: monoDesc, size: size) ?? NSFont(descriptor: descriptor, size: size) ?? base
            } else {
                resolved = NSFont(descriptor: descriptor, size: size) ?? base
            }
        } else {
            resolved = base
        }
        fonts[key] = resolved
        return resolved
    }

    static func nsWeight(_ weight: Font.Weight) -> NSFont.Weight {
        switch weight {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .medium
        }
    }
}

extension NSFont {
    /// Where a `CATextLayer` sits in a pill `height` tall, in a flipped view, so its capitals are centred.
    /// Centring its line box left them about half a point low: the box reserves room for accents above.
    func pillTextY(height: CGFloat, scale: CGFloat) -> CGFloat {
        (((height + capHeight) / 2 - ascender) * scale).rounded(.down) / scale
    }
}

/// Cached single-character CoreText bitmaps: renders each `(character, font, rgba, scale)`
/// once into a tiny CPU CGContext (~20x30 px) and reuses the `CGImage` forever.
/// Takes a pre-resolved `ResolvedColor` so cache hits perform ZERO ColorSync conversions!
@MainActor
final class GlyphAtlas {
    static let shared = GlyphAtlas()

    struct Metrics {
        let lineHeight: CGFloat
        let baselineOffset: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
    }

    struct Entry {
        let image: CGImage
        let width: CGFloat
        let height: CGFloat
        let advance: CGFloat
    }

    private struct FontID: Hashable {
        let sizeTenths: Int
        let weightRaw: Int
        let rounded: Bool
        let monospacedDigits: Bool
    }

    private struct GlyphKey: Hashable {
        let character: Character
        let fontID: FontID
        let rgba: UInt32
        let scaleHalf: UInt8
    }

    private struct AdvanceKey: Hashable {
        let character: Character
        let fontID: FontID
    }

    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    private var entries: [GlyphKey: Entry] = [:]
    private var advances: [AdvanceKey: CGFloat] = [:]
    private var metricsCache: [FontID: Metrics] = [:]

    @inline(__always)
    private func makeFontID(size: CGFloat, weight: NSFont.Weight, rounded: Bool, monospacedDigits: Bool) -> FontID {
        FontID(
            sizeTenths: Int((size * 10).rounded()),
            weightRaw: Int((weight.rawValue * 1000).rounded()),
            rounded: rounded,
            monospacedDigits: monospacedDigits
        )
    }

    func metrics(size: CGFloat, weight: NSFont.Weight, rounded: Bool, monospacedDigits: Bool) -> Metrics {
        let id = makeFontID(size: size, weight: weight, rounded: rounded, monospacedDigits: monospacedDigits)
        if let hit = metricsCache[id] { return hit }
        let font = FontCache.font(size: size, weight: weight, rounded: rounded, monospacedDigits: monospacedDigits)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let leading = CTFontGetLeading(font)
        let height = ceil(ascent + descent + leading)
        let m = Metrics(lineHeight: height, baselineOffset: ceil(descent), ascent: ascent, descent: descent)
        metricsCache[id] = m
        return m
    }

    func advance(for character: Character, size: CGFloat, weight: NSFont.Weight, rounded: Bool, monospacedDigits: Bool) -> CGFloat {
        let id = makeFontID(size: size, weight: weight, rounded: rounded, monospacedDigits: monospacedDigits)
        let key = AdvanceKey(character: character, fontID: id)
        if let hit = advances[key] { return hit }
        let font = FontCache.font(size: size, weight: weight, rounded: rounded, monospacedDigits: monospacedDigits)
        let attr = NSAttributedString(string: String(character), attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attr)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        advances[key] = width
        return width
    }

    func measureWidth(_ text: String, size: CGFloat, weight: NSFont.Weight, rounded: Bool, monospacedDigits: Bool) -> CGFloat {
        var total: CGFloat = 0
        for ch in text {
            total += advance(for: ch, size: size, weight: weight, rounded: rounded, monospacedDigits: monospacedDigits)
        }
        return ceil(total)
    }

    func glyph(
        for character: Character,
        size: CGFloat,
        weight: NSFont.Weight,
        rounded: Bool,
        monospacedDigits: Bool,
        color: ResolvedColor,
        scale: CGFloat
    ) -> Entry? {
        let id = makeFontID(size: size, weight: weight, rounded: rounded, monospacedDigits: monospacedDigits)
        let clampedScale = max(1, min(4, scale))
        let key = GlyphKey(character: character, fontID: id, rgba: color.rgba, scaleHalf: UInt8((clampedScale * 2).rounded()))
        if let hit = entries[key] { return hit }

        let font = FontCache.font(size: size, weight: weight, rounded: rounded, monospacedDigits: monospacedDigits)
        let m = metrics(size: size, weight: weight, rounded: rounded, monospacedDigits: monospacedDigits)
        let adv = advance(for: character, size: size, weight: weight, rounded: rounded, monospacedDigits: monospacedDigits)
        let pad: CGFloat = 1
        let width = max(1, ceil(adv + pad * 2))
        let height = max(1, m.lineHeight)
        let pxW = max(1, Int(ceil(width * clampedScale)))
        let pxH = max(1, Int(ceil(height * clampedScale)))

        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: pxW * 4,
            space: Self.colorSpace,
            bitmapInfo: Self.bitmapInfo
        ) else { return nil }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(false)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.scaleBy(x: clampedScale, y: clampedScale)

        let attr = NSAttributedString(string: String(character), attributes: [
            .font: font,
            .foregroundColor: color.nsColor,
        ])
        let line = CTLineCreateWithAttributedString(attr)
        ctx.textPosition = CGPoint(x: pad, y: m.baselineOffset)
        CTLineDraw(line, ctx)

        guard let image = ctx.makeImage() else { return nil }
        let entry = Entry(image: image, width: width, height: height, advance: adv)
        if entries.count > 1024 { entries.removeAll(keepingCapacity: true) }
        entries[key] = entry
        return entry
    }
}

/// Pure `CALayer` rolling text engine: zero `NSView` hierarchy, zero AppKit `needsLayout`
/// bubbling up to `NSWindow`, zero ColorSync per tick, and participates in the caller's single
/// coalesced `CATransaction`!
@MainActor
final class RollingTextLayer: CALayer {
    private static let timingFunction = CAMediaTimingFunction(controlPoints: 0.215, 0.61, 0.355, 1)

    private var currentText = ""
    private var currentChars: [Character] = []
    private var currentValue: Double = 0
    private var currentDimmedFrom: Int = Int.max
    private var fontSize: CGFloat = 13
    private var fontWeight: NSFont.Weight = .medium
    private var rounded = true
    private var color = ThemeColors.light.label
    private var displayScale: CGFloat = 2
    private var slotLayers: [CALayer] = []
    private var outgoingLayers: [CALayer] = []
    private var hasRendered = false

    private(set) var contentWidth: CGFloat = 0
    private(set) var contentHeight: CGFloat = 0

    override init() {
        super.init()
        masksToBounds = true
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(
        text: String,
        value: Double,
        dimmedFrom: Int = Int.max,
        animates: Bool,
        reduceMotion: Bool,
        fontSize: CGFloat,
        fontWeight: NSFont.Weight,
        rounded: Bool,
        color: ResolvedColor,
        scale: CGFloat
    ) {
        let clampedScale = max(1, scale)
        let styleChanged = self.fontSize != fontSize
            || self.fontWeight != fontWeight
            || self.rounded != rounded
            || self.color.rgba != color.rgba
            || self.displayScale != clampedScale
            || self.currentDimmedFrom != dimmedFrom

        if hasRendered && text == currentText && !styleChanged {
            currentValue = value
            return
        }

        let oldChars = currentChars
        let oldDimmedFrom = currentDimmedFrom
        let oldValue = currentValue
        let shouldRoll = hasRendered && !styleChanged && animates && !reduceMotion && text != currentText && !oldChars.isEmpty

        self.currentText = text
        self.currentChars = Array(text)
        self.currentValue = value
        self.currentDimmedFrom = dimmedFrom
        self.fontSize = fontSize
        self.fontWeight = fontWeight
        self.rounded = rounded
        self.color = color
        self.displayScale = clampedScale
        self.hasRendered = true

        if shouldRoll {
            renderWithRoll(oldChars: oldChars, oldDimmedFrom: oldDimmedFrom, up: value >= oldValue)
        } else {
            renderStatic()
        }
    }

    private func renderStatic() {
        let atlas = GlyphAtlas.shared
        let chars = currentChars
        let scale = displayScale
        ensureSlotCount(chars.count)
        for out in outgoingLayers {
            out.removeAllAnimations()
            if !out.isHidden { out.isHidden = true }
        }

        var x: CGFloat = 0
        for i in 0..<chars.count {
            let ch = chars[i]
            let dimmed = i >= currentDimmedFrom
            let slot = slotLayers[i]
            slot.removeAllAnimations()
            slot.transform = CATransform3DIdentity
            slot.opacity = dimmed ? 0.65 : 1.0
            if let entry = atlas.glyph(for: ch, size: fontSize, weight: fontWeight, rounded: rounded, monospacedDigits: true, color: color, scale: scale) {
                slot.contents = entry.image
                slot.contentsScale = scale
                slot.frame = CGRect(x: x - 1, y: 0, width: entry.width, height: entry.height)
                x += entry.advance
            } else {
                slot.contents = nil
                slot.frame = .zero
            }
        }
        contentWidth = ceil(x)
        contentHeight = atlas.metrics(size: fontSize, weight: fontWeight, rounded: rounded, monospacedDigits: true).lineHeight
    }

    private func renderWithRoll(oldChars: [Character], oldDimmedFrom: Int, up: Bool) {
        let atlas = GlyphAtlas.shared
        let chars = currentChars
        let scale = displayScale
        let m = atlas.metrics(size: fontSize, weight: fontWeight, rounded: rounded, monospacedDigits: true)
        let travel = (up ? -1 : 1) * m.lineHeight
        let duration = RollingText.duration
        var usedOutgoing = 0

        ensureSlotCount(chars.count)
        var x: CGFloat = 0
        let newCount = chars.count
        let oldCount = oldChars.count

        for i in 0..<newCount {
            let ch = chars[i]
            let fromEnd = newCount - 1 - i
            let oldIdx = oldCount - 1 - fromEnd
            let prevChar: Character? = oldIdx >= 0 ? oldChars[oldIdx] : nil
            let dimmed = i >= currentDimmedFrom
            let targetOpacity: Float = dimmed ? 0.65 : 1.0
            let slot = slotLayers[i]

            guard let entry = atlas.glyph(for: ch, size: fontSize, weight: fontWeight, rounded: rounded, monospacedDigits: true, color: color, scale: scale) else {
                slot.contents = nil
                slot.frame = .zero
                continue
            }

            let rect = CGRect(x: x - 1, y: 0, width: entry.width, height: entry.height)
            x += entry.advance

            if let prevChar, prevChar != ch {
                if let oldEntry = atlas.glyph(for: prevChar, size: fontSize, weight: fontWeight, rounded: rounded, monospacedDigits: true, color: color, scale: scale) {
                    let oldDimmed = oldIdx >= oldDimmedFrom
                    let out = nextOutgoingLayer(index: usedOutgoing)
                    usedOutgoing += 1
                    out.removeAllAnimations()
                    out.isHidden = false
                    out.contents = oldEntry.image
                    out.contentsScale = scale
                    out.frame = rect
                    out.transform = CATransform3DMakeTranslation(0, travel, 0)
                    out.opacity = 0

                    let outMove = CABasicAnimation(keyPath: "transform.translation.y")
                    outMove.fromValue = 0
                    outMove.toValue = travel
                    let outFade = CABasicAnimation(keyPath: "opacity")
                    outFade.fromValue = oldDimmed ? 0.65 : 1.0
                    outFade.toValue = 0
                    let outGroup = CAAnimationGroup()
                    outGroup.animations = [outMove, outFade]
                    outGroup.duration = duration
                    outGroup.timingFunction = Self.timingFunction
                    out.add(outGroup, forKey: "rollOut")
                }

                slot.removeAllAnimations()
                slot.contents = entry.image
                slot.contentsScale = scale
                slot.frame = rect
                slot.transform = CATransform3DIdentity
                slot.opacity = targetOpacity

                let inMove = CABasicAnimation(keyPath: "transform.translation.y")
                inMove.fromValue = -travel
                inMove.toValue = 0
                let inFade = CABasicAnimation(keyPath: "opacity")
                inFade.fromValue = 0
                inFade.toValue = targetOpacity
                let inGroup = CAAnimationGroup()
                inGroup.animations = [inMove, inFade]
                inGroup.duration = duration
                inGroup.timingFunction = Self.timingFunction
                slot.add(inGroup, forKey: "rollIn")
            } else {
                slot.removeAllAnimations()
                slot.contents = entry.image
                slot.contentsScale = scale
                slot.frame = rect
                slot.transform = CATransform3DIdentity
                slot.opacity = targetOpacity
            }
        }

        // Hide any unused pooled outgoing layers — zero asyncAfter timers, zero per-tick allocations!
        for i in usedOutgoing..<outgoingLayers.count {
            let out = outgoingLayers[i]
            out.removeAllAnimations()
            if !out.isHidden { out.isHidden = true }
        }
        contentWidth = ceil(x)
        contentHeight = m.lineHeight
    }

    private func nextOutgoingLayer(index: Int) -> CALayer {
        if index < outgoingLayers.count { return outgoingLayers[index] }
        let l = CALayer()
        l.contentsGravity = .center
        addSublayer(l)
        outgoingLayers.append(l)
        return l
    }

    private func ensureSlotCount(_ count: Int) {
        while slotLayers.count < count {
            let l = CALayer()
            l.contentsGravity = .center
            addSublayer(l)
            slotLayers.append(l)
        }
        while slotLayers.count > count {
            slotLayers.removeLast().removeFromSuperlayer()
        }
    }
}

/// A price whose fractional part sits back at 65 % so the whole number reads first.
struct PriceView: View {
    let value: Double
    let scale: Int
    var size: CGFloat = 13
    var weight: Font.Weight = .medium
    var compact = false
    @Environment(\.smartPrices) private var smart

    private static let decimalSep: Character = Character(Locale.current.decimalSeparator ?? ".")

    var body: some View {
        let text = PriceText.string(value, scale: scale, compact: compact, smart: smart)
        let dimmedFrom = text.firstIndex(of: Self.decimalSep).map { text.distance(from: text.startIndex, to: $0) } ?? Int.max
        RollingText(
            text: text,
            value: value,
            dimmedFrom: dimmedFrom,
            fontSize: size,
            fontWeight: FontCache.nsWeight(weight),
            rounded: true,
            textColor: .labelColor
        )
    }
}

/// A spoken label with a live value. The natively drawn prices are invisible to VoiceOver, and reading the value
/// here means a tick re-evaluates this modifier alone, not the view it sits on.
struct LiveAccessibility: ViewModifier {
    var label = ""
    let value: () -> String?

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(label)
            .accessibilityValue(value() ?? "")
    }
}

/// SwiftUI wrapper around `RollingTextLayer` for any non-native call site.
struct RollingText: NSViewRepresentable {
    let text: String
    let value: Double
    var dimmedFrom = Int.max
    var animates = true
    var fontSize: CGFloat = 13
    var fontWeight: NSFont.Weight = .medium
    var rounded = true
    var textColor: NSColor = .labelColor

    static let duration = 0.35 * Motion.slowdown

    func makeNSView(context: Context) -> RollingLabelNSView {
        let view = RollingLabelNSView()
        view.update(
            text: text,
            value: value,
            dimmedFrom: dimmedFrom,
            animates: false,
            reduceMotion: context.environment.accessibilityReduceMotion,
            fontSize: fontSize,
            fontWeight: fontWeight,
            rounded: rounded,
            textColor: textColor,
            scale: context.environment.displayScale
        )
        return view
    }

    func updateNSView(_ view: RollingLabelNSView, context: Context) {
        view.update(
            text: text,
            value: value,
            dimmedFrom: dimmedFrom,
            animates: animates,
            reduceMotion: context.environment.accessibilityReduceMotion,
            fontSize: fontSize,
            fontWeight: fontWeight,
            rounded: rounded,
            textColor: textColor,
            scale: context.environment.displayScale
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RollingLabelNSView, context: Context) -> CGSize? {
        let width = GlyphAtlas.shared.measureWidth(text, size: fontSize, weight: fontWeight, rounded: rounded, monospacedDigits: true)
        let height = GlyphAtlas.shared.metrics(size: fontSize, weight: fontWeight, rounded: rounded, monospacedDigits: true).lineHeight
        return CGSize(width: width, height: height)
    }
}

@MainActor
final class RollingLabelNSView: NSView {
    private let textLayer = RollingTextLayer()
    private var lastTextColor: NSColor = .labelColor
    private var lastParams: (String, Double, Int, Bool, CGFloat, NSFont.Weight, Bool, CGFloat)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(textLayer)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let p = lastParams {
            update(text: p.0, value: p.1, dimmedFrom: p.2, animates: false, reduceMotion: p.3, fontSize: p.4, fontWeight: p.5, rounded: p.6, textColor: lastTextColor, scale: p.7)
        }
    }

    func update(
        text: String,
        value: Double,
        dimmedFrom: Int,
        animates: Bool,
        reduceMotion: Bool,
        fontSize: CGFloat,
        fontWeight: NSFont.Weight,
        rounded: Bool,
        textColor: NSColor,
        scale: CGFloat
    ) {
        lastTextColor = textColor
        lastParams = (text, value, dimmedFrom, reduceMotion, fontSize, fontWeight, rounded, scale)
        var resolved = ResolvedColor(hex: 0x000000)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = ResolvedColor(nsColor: textColor)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.update(text: text, value: value, dimmedFrom: dimmedFrom, animates: animates, reduceMotion: reduceMotion, fontSize: fontSize, fontWeight: fontWeight, rounded: rounded, color: resolved, scale: scale)
        textLayer.frame = CGRect(x: 0, y: 0, width: textLayer.contentWidth, height: textLayer.contentHeight)
        CATransaction.commit()
        setAccessibilityValue(text)
        setAccessibilityLabel(text)
    }
}

enum Format {
    /// `+478.20` / `-41.80`, at the quote's own precision.
    static func change(_ value: Double, scale: Int, smart: Bool = true) -> String {
        let digits = PriceText.decimals(value, scale: scale, compact: false, smart: smart)
        return PriceText.fixed(value, fractionDigits: digits, alwaysSign: true)
    }

    /// Converter amounts: fiat 2 decimals (none for currencies without minor units), coins up to 6 significant digits.
    static func amount(_ value: Double, currency: Currency) -> String {
        if currency.isCrypto {
            return value.formatted(.number.precision(.significantDigits(1...6)))
        }
        return PriceText.fixed(value, fractionDigits: wholeOnly.contains(currency.code) ? 0 : 2)
    }

    /// The same amount without grouping, for editing.
    static func editable(_ value: Double, currency: Currency) -> String {
        let decimals = currency.isCrypto ? 6 : (wholeOnly.contains(currency.code) ? 0 : 2)
        var text = String(format: "%.\(decimals)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    private static let wholeOnly: Set<String> = ["JPY", "KRW", "VND", "IDR"]
    private static let groupingByte: UInt8? = {
        let g = Locale.current.groupingSeparator
        let d = Locale.current.decimalSeparator
        guard let g, g != d, g.utf8.count == 1 else { return nil }
        return g.utf8.first
    }()
    private static let decimalIsComma: Bool = Locale.current.decimalSeparator == ","

    /// Reads what the user typed or pasted, tolerating grouping separators and either decimal mark.
    static func parse(_ text: String) -> Double? {
        guard !text.isEmpty else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(text.utf8.count)
        let grp = groupingByte
        let decComma = decimalIsComma
        var hasNonASCII = false
        for b in text.utf8 {
            if b >= 0x80 { hasNonASCII = true; break }
            if b >= 48 && b <= 57 {
                out.append(b)
            } else if b == 0x2D {
                out.append(b)
            } else if b == 0x2E {
                if grp != 0x2E { out.append(0x2E) }
            } else if b == 0x2C {
                if decComma { out.append(0x2E) }
            }
        }
        if !hasNonASCII {
            return Double(String(decoding: out, as: UTF8.self))
        }
        let locale = Locale.current
        var cleaned = text.trimmingCharacters(in: .whitespaces)
        if let grouping = locale.groupingSeparator, grouping != locale.decimalSeparator {
            cleaned = cleaned.replacingOccurrences(of: grouping, with: "")
        }
        cleaned = cleaned.replacingOccurrences(of: ",", with: locale.decimalSeparator == "," ? "." : "")
        if let decimal = locale.decimalSeparator, decimal != "." {
            cleaned = cleaned.replacingOccurrences(of: decimal, with: ".")
        }
        cleaned = cleaned.filter { $0.isNumber || $0 == "." || $0 == "-" }
        return Double(cleaned)
    }

    static func rate(_ value: Double) -> String {
        guard value.isFinite else { return value.formatted(.number.precision(.significantDigits(5...5))) }
        let mag = abs(value)
        if mag == 0 { return "0.0000" }
        let intDigits = Int(floor(log10(mag))) + 1
        let frac = 5 - intDigits
        if frac >= 0 && frac <= 8 {
            return PriceText.fixed(value, fractionDigits: frac)
        }
        return value.formatted(.number.precision(.significantDigits(5...5)))
    }
}

extension Asset.Kind {
    var title: String {
        switch self {
        case .stock: L10n.text("股票")
        case .forex: L10n.text("外汇")
        case .crypto: L10n.text("加密货币")
        case .index: L10n.text("指数")
        case .futures: L10n.text("期货")
        case .fund: L10n.text("基金")
        case .commodity: L10n.text("商品")
        case .other: L10n.text("其他")
        }
    }
}

extension ChartRange {
    var title: String {
        switch self {
        case .hour: L10n.text("1小时")
        case .fourHours: L10n.text("4小时")
        case .day: L10n.text("1日")
        case .week: L10n.text("1周")
        case .month: L10n.text("1月")
        case .quarter: L10n.text("3月")
        case .year: L10n.text("1年")
        case .all: L10n.text("全部")
        }
    }
}

extension Quote.Session {
    var label: String? {
        switch self {
        case .closed: L10n.text("已收盘")
        case .pre: L10n.text("盘前")
        case .post: L10n.text("盘后")
        case .overnight: L10n.text("夜盘")
        case .regular: nil
        }
    }
}

extension Quote {
    /// 已收盘 · 延迟 15 分钟, or nil for a plain live regular session.
    func statusCaption(extendedHours: Bool) -> String? {
        var parts: [String] = []
        if let label = display(extendedHours: extendedHours).session.label {
            parts.append(label)
        }
        if delay > 0 { parts.append(L10n.format("延迟 %d 分钟", max(1, delay / 60))) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Runs `apply` with the initial value of `read()` on the next main-queue turn, then re-runs it
/// whenever any tracked `@Observable` property read inside `read()` changes. Stops automatically
/// once `read()` returns `nil` (for instance, after a weakly captured owner deallocates).
@MainActor
func observeChanges<T>(
    _ read: @escaping @MainActor () -> T?,
    apply: @escaping @MainActor (T) -> Void
) {
    func step() {
        guard let value = withObservationTracking({
            read()
        }, onChange: {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { step() }
            }
        }) else {
            return
        }
        apply(value)
    }
    DispatchQueue.main.async {
        MainActor.assumeIsolated { step() }
    }
}

/// The springs and timings, defined once.
enum Motion {
    /// `-KobanSlowMotion 10` stretches every timing, so the real animations can be sampled frame by frame.
    static let slowdown = max(1, UserDefaults.standard.double(forKey: "KobanSlowMotion"))
    static let spring = Animation.spring(response: 0.26 * slowdown, dampingFraction: 0.86)
    static let hover = Animation.easeOut(duration: 0.12 * slowdown)
    static let close = Animation.easeIn(duration: 0.14 * slowdown)
}
