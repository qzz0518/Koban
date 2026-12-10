import AppKit
import KobanCore
import Observation
import SwiftUI

/// Per-logo observable cell so loading one icon only invalidates views showing that icon.
@MainActor
@Observable
final class LogoSlot {
    var entry: LogoStore.Entry
    init(_ entry: LogoStore.Entry = .loading) { self.entry = entry }
}

/// TradingView's SVG logos, rasterized once into small cached `CGImage` bitmaps (no repeated SVG
/// re-rasterization and no SwiftUI `Canvas` masking). `URLCache` keeps the raw bytes on disk.
@MainActor
final class LogoStore {
    static let shared = LogoStore()

    enum Entry { case loading, image(NSImage, CGImage), missing }

    private(set) var entries: [String: Entry] = [:]
    private var slots: [String: LogoSlot] = [:]
    private var inFlight: Set<String> = []
    private var compositeCache: [CompositeKey: CGImage] = [:]

    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    private struct CompositeKey: Hashable {
        let baseID: String?
        let quoteID: String?
        let fallback: String
        let sizeTenths: Int
        let isDark: Bool
        let scaleHalf: UInt8
        let baseLoaded: Bool
        let quoteLoaded: Bool
    }

    func slot(for id: String) -> LogoSlot {
        if let existing = slots[id] { return existing }
        let created = LogoSlot(entries[id] ?? .loading)
        slots[id] = created
        return created
    }

    func cgImage(for id: String) -> CGImage? {
        if case .image(_, let cg)? = entries[id] { return cg }
        return nil
    }

    func nsImage(for id: String) -> NSImage? {
        if case .image(let ns, _)? = entries[id] { return ns }
        return nil
    }

    func load(_ id: String) async {
        if entries[id] != nil || inFlight.contains(id) { return }
        inFlight.insert(id)
        entries[id] = .loading
        slot(for: id).entry = .loading
        var image: (NSImage, CGImage)?, cdnFailed = false
        if !mirrorOnly, !cdnUnreachable {
            do { image = try await Self.fetch(Logo.url(id), timeout: 8) } catch { cdnFailed = true }
        }
        if image == nil {
            image = try? await Self.fetch(Logo.mirrorURL(id), timeout: 20)
            // Only a CDN failure the mirror survived means the CDN is blocked; a dead network fails both.
            if cdnFailed, image != nil { cdnUnreachable = true }
        }
        inFlight.remove(id)
        let entry: Entry = image.map { .image($0.0, $0.1) } ?? .missing
        entries[id] = entry
        slot(for: id).entry = entry
    }

    /// Set once TradingView's logo CDN fails at the network level (some networks block it);
    /// later logos then go straight to the mirror instead of waiting out the timeout each.
    private var cdnUnreachable = false

    /// 图标总是走备用源: skip TradingView's CDN entirely. Turning it on retries the logos that failed.
    var mirrorOnly = false {
        didSet {
            guard mirrorOnly, !oldValue else { return }
            for (id, entry) in entries {
                if case .missing = entry { entries[id] = nil; prefetch(id) }
            }
        }
    }

    private static func fetch(_ url: URL, timeout: TimeInterval) async throws -> (NSImage, CGImage)? {
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: timeout)
        let (data, response) = try await HTTP.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return rasterize(data: data, pixelSize: 96)
    }

    /// Triggers an async fetch if `id` has not been requested yet.
    func prefetch(_ id: String) {
        guard entries[id] == nil && !inFlight.contains(id) else { return }
        Task { await load(id) }
    }

    /// Rasterizes downloaded SVG/image data ONCE into a compact 96x96 premultiplied BGRA bitmap.
    private static func rasterize(data: Data, pixelSize: Int) -> (NSImage, CGImage)? {
        guard let source = NSImage(data: data) else { return nil }
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: pixelSize * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }
        ctx.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        source.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        let bitmapNS = NSImage(cgImage: cg, size: NSSize(width: pixelSize / 2, height: pixelSize / 2))
        return (bitmapNS, cg)
    }

    /// Returns a pre-composited circular single or cut-out pair logo `CGImage`, cached by exact key.
    /// Completely avoids SwiftUI `Canvas` + `.mask(.destinationOut)` offscreen GPU compositing.
    func composedBadge(
        baseID: String?,
        quoteID: String?,
        fallback: String,
        size: CGFloat,
        isDark: Bool,
        scale: CGFloat
    ) -> CGImage? {
        let baseEntry = baseID.map { entries[$0] ?? .loading } ?? .missing
        let quoteEntry = quoteID.map { entries[$0] ?? .loading }
        let baseCG: CGImage? = if case .image(_, let cg) = baseEntry { cg } else { nil }
        let quoteCG: CGImage? = if case .image(_, let cg)? = quoteEntry { cg } else { nil }
        let clampedScale = max(1, min(4, scale))

        let key = CompositeKey(
            baseID: baseID,
            quoteID: quoteID,
            fallback: fallback,
            sizeTenths: Int((size * 10).rounded()),
            isDark: isDark,
            scaleHalf: UInt8((clampedScale * 2).rounded()),
            baseLoaded: baseCG != nil,
            quoteLoaded: quoteCG != nil
        )
        if let cached = compositeCache[key] { return cached }

        let px = max(2, Int(ceil(size * clampedScale)))
        guard let ctx = CGContext(
            data: nil,
            width: px,
            height: px,
            bitsPerComponent: 8,
            bytesPerRow: px * 4,
            space: Self.colorSpace,
            bitmapInfo: Self.bitmapInfo
        ) else { return nil }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        // Flip to top-left origin so geometry matches SwiftUI exactly.
        ctx.translateBy(x: 0, y: CGFloat(px))
        ctx.scaleBy(x: clampedScale, y: -clampedScale)

        let bgFill = isDark ? CGColor(red: 1, green: 1, blue: 1, alpha: 0.10) : CGColor(red: 0, green: 0, blue: 0, alpha: 0.08)
        let ringColor = isDark ? CGColor(red: 1, green: 1, blue: 1, alpha: 0.12) : CGColor(red: 0, green: 0, blue: 0, alpha: 0.07)
        let textColor = isDark ? NSColor(white: 1, alpha: 0.65) : NSColor(white: 0, alpha: 0.55)

        func drawDisc(in rect: CGRect, entry: Entry, initial: String) {
            ctx.saveGState()
            ctx.addEllipse(in: rect)
            ctx.clip()
            ctx.setFillColor(bgFill)
            ctx.fill(rect)
            switch entry {
            case .image(_, let cg):
                // Counter-flip so CGImage draws upright inside flipped context.
                ctx.saveGState()
                ctx.translateBy(x: rect.minX, y: rect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(cg, in: CGRect(origin: .zero, size: rect.size))
                ctx.restoreGState()
            case .missing:
                let letter = String(initial.prefix(1)).uppercased()
                if !letter.isEmpty {
                    let font = FontCache.font(size: rect.width * 0.52, weight: .semibold, rounded: true, monospacedDigits: false)
                    let attr = NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: textColor])
                    let line = CTLineCreateWithAttributedString(attr)
                    var ascent: CGFloat = 0, descent: CGFloat = 0
                    let w = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
                    ctx.saveGState()
                    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                    ctx.textPosition = CGPoint(x: rect.midX - w / 2, y: rect.midY + (ascent - descent) / 2)
                    CTLineDraw(line, ctx)
                    ctx.restoreGState()
                }
            case .loading:
                break
            }
            ctx.restoreGState()

            // Inner hairline ring.
            let lineWidth: CGFloat = 0.75
            ctx.setStrokeColor(ringColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
        }

        if let quoteEntry {
            let disc = (size * 0.7).rounded()
            let gap = max(1, size / 18)
            let quoteRect = CGRect(x: size - disc, y: size - disc, width: disc, height: disc)
            let baseRect = CGRect(x: 0, y: 0, width: disc, height: disc)
            drawDisc(in: quoteRect, entry: quoteEntry, initial: String(fallback.suffix(3)))
            // Real transparent cut-out gap around the front disc.
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in: baseRect.insetBy(dx: -gap, dy: -gap))
            ctx.restoreGState()
            drawDisc(in: baseRect, entry: baseEntry, initial: fallback)
        } else {
            drawDisc(in: CGRect(x: 0, y: 0, width: size, height: size), entry: baseEntry, initial: fallback)
        }

        guard let result = ctx.makeImage() else { return nil }
        if compositeCache.count > 256 { compositeCache.removeAll(keepingCapacity: true) }
        compositeCache[key] = result
        return result
    }
}

/// An asset's logo rendered from the pre-composited bitmap cache (zero `Canvas`, zero `.mask`).
struct AssetLogo: View {
    let asset: Asset
    var size: CGFloat = 28

    var body: some View {
        let isPair = asset.logos.count >= 2 && !(asset.kind == .crypto && (asset.currency == "USD" || asset.currency == "USDT" || asset.currency == "USDC"))
        CachedLogoBadge(
            baseID: asset.logos.first,
            quoteID: isPair ? asset.logos[1] : nil,
            fallback: asset.label,
            size: size
        )
        .accessibilityHidden(true)
    }
}

struct CurrencyLogo: View {
    let currency: Currency
    var size: CGFloat = 22

    var body: some View {
        CachedLogoBadge(
            baseID: currency.logo,
            quoteID: nil,
            fallback: currency.code,
            size: size
        )
        .accessibilityHidden(true)
    }
}

/// Displays a cached single or pair logo `CGImage` and subscribes ONLY to its own 1–2 `LogoSlot`s.
private struct CachedLogoBadge: View {
    let baseID: String?
    let quoteID: String?
    let fallback: String
    let size: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let store = LogoStore.shared
        // Subscribe ONLY to the specific logo slot(s) for this badge.
        let _ = baseID.map { store.slot(for: $0).entry }
        let _ = quoteID.map { store.slot(for: $0).entry }
        let cg = store.composedBadge(
            baseID: baseID,
            quoteID: quoteID,
            fallback: fallback,
            size: size,
            isDark: colorScheme == .dark,
            scale: displayScale
        )
        Group {
            if let cg {
                Image(decorative: cg, scale: displayScale)
                    .resizable()
                    .interpolation(.high)
            } else {
                Circle().fill(.quaternary)
            }
        }
        .frame(width: size, height: size)
        // Unstructured fetch: a badge that disappears must not cancel the download and mark the logo missing.
        .task(id: baseID) { if let baseID { store.prefetch(baseID) } }
        .task(id: quoteID) { if let quoteID { store.prefetch(quoteID) } }
    }
}
