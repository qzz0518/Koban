import AppKit
import CoreText
import KobanCore
import Observation
import SwiftUI

/// Converter tray, then the watchlist: pinned assets first in a faint warm group, the rest below.
struct MainBody: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let pinned = model.pinnedAssets, others = model.otherAssets
        VStack(alignment: .leading, spacing: 10) {
            if model.preferences.showsTray {
                ConverterTray()
                    .padding(.horizontal, 12)
                    .rise(index: 0)
            }
            if model.preferences.watchlist.isEmpty {
                EmptyWatchlist()
                    .rise(index: 1)
            } else {
                VStack(spacing: 10) {
                    if !pinned.isEmpty {
                        RowGroup(assets: pinned, offset: 1, pinned: true)
                    }
                    if !others.isEmpty {
                        RowGroup(assets: others, offset: 1 + pinned.count, pinned: false)
                    }
                }
                .padding(.horizontal, 8)
            }
        }
        .animation(Motion.spring, value: model.preferences.watchlist.map(\.id))
        .animation(Motion.spring, value: model.preferences.menuBar)
        .animation(Motion.spring, value: model.spotlightID)
        .animation(Motion.spring, value: model.preferences.showsTray)
    }
}

private struct RowGroup: View {
    let assets: [Asset]
    let offset: Int
    let pinned: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(assets.enumerated()), id: \.element.id) { index, asset in
                WatchlistRow(asset: asset, pinned: pinned)
                    .id(asset.id)
                    .rise(index: offset + index)
            }
        }
        .padding(pinned ? 2 : 0)
        .background {
            if pinned {
                // A barely-there warm sheen.
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [Palette.champagne.opacity(colorScheme == .dark ? 0.07 : 0.16), Palette.gold.opacity(colorScheme == .dark ? 0.02 : 0.04)], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
    }
}

extension View {
    /// Rows rise in with a 20 ms stagger on the first open; later opens only move the shell.
    func rise(index: Int) -> some View { modifier(Rise(index: index)) }
}

private struct Rise: ViewModifier {
    let index: Int
    @Environment(AppModel.self) private var model
    @Environment(\.openProgress) private var progress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        // First open only. Rows start 80 ms in, 20 ms apart (capped at the fourth), 200 ms each: done by 340 ms.
        if model.opensSoFar <= 1, !reduceMotion, !model.riseSettled {
            let step = Double(min(index, 3))
            content
                .opacity(progress)
                .offset(y: (1 - progress) * 8)
                .animation(.easeOut(duration: 0.2 * Motion.slowdown).delay(step * 0.02 * Motion.slowdown), value: progress)
        } else {
            content
        }
    }
}

private struct EmptyWatchlist: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            MascotView(mood: .neutral, look: 0.6, blinks: false)
                .frame(width: 44, height: 44)
                .opacity(0.9)
            Text(L10n.text("还没有自选"))
                .font(.system(size: 13, weight: .semibold))
            HStack(spacing: 4) {
                Text(L10n.text("点右上角的"))
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .bold))
                Text(L10n.text("搜索股票、汇率或加密货币。"))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
    }
}

struct WatchlistRow: View {
    let asset: Asset
    let pinned: Bool

    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        // Notice: `WatchlistRow` intentionally does NOT observe `market.quote(for:)`!
        // The live sparkline, rolling price, and change pill observe `QuoteSlot` natively inside
        // `LiveRowTrailingNSView`, so 1-second quote ticks cause ZERO SwiftUI ViewGraph or layout work!
        let spotlit = model.spotlightID == asset.id
        let dimmed = model.spotlightID != nil && !spotlit
        let keyboard = model.keyboardRow == asset.id
        let hovered = (hovering || model.debug.hoverRow == asset.id) && !spotlit
        let compact = model.preferences.density == .compact
        VStack(spacing: 0) {
            Button(action: toggle) {
                RowContent(asset: asset, pinned: pinned, compact: compact, spotlit: spotlit)
            }
            .buttonStyle(.plain)
            .modifier(LiveAccessibility(label: asset.displayName) {
                model.market.quote(for: asset.id).map { quote in
                    let d = quote.display(extendedHours: model.preferences.showsExtendedHours)
                    var parts: [String] = []
                    if d.isExtended, let label = d.session.label { parts.append(label) }
                    parts.append(PriceText.string(d.price, scale: quote.priceScale, smart: model.preferences.precision == .smart))
                    parts.append(PriceText.percent(d.changePercent))
                    return parts.joined(separator: ", ")
                }
            })
            if spotlit {
                SpotlightCard(asset: asset)
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
        }
        .background {
            RoundedRectangle(cornerRadius: spotlit ? 18 : 12, style: .continuous)
                .fill(.primary.opacity(hovered ? 0.06 : 0))
        }
        .modifier(SpotlightLift(on: spotlit))
        .overlay {
            RoundedRectangle(cornerRadius: spotlit ? 18 : 12, style: .continuous)
                .strokeBorder(Palette.gold.opacity(keyboard || spotlit ? 0.8 : 0), lineWidth: 1)
        }
        .scaleEffect(hovered ? 1.01 : 1)
        .opacity(dimmed ? 0.55 : 1)
        .onHover { hovering in withAnimation(Motion.hover) { self.hovering = hovering } }
        .contextMenu { RowMenu(asset: asset) }
        .accessibilityElement(children: .contain)
    }

    private func toggle() {
        withAnimation(Motion.spring) {
            model.spotlightID = model.spotlightID == asset.id ? nil : asset.id
            // On a closed row the gold ring belongs to the arrow keys; a click takes over from them.
            model.keyboardRow = nil
        }
    }
}

/// The spotlight row lifts into an elevated card.
private struct SpotlightLift: ViewModifier {
    let on: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        content
            .background {
                shape
                    .fill(dark ? Color.white.opacity(0.07) : Color.white.opacity(0.85))
                    .shadow(color: .black.opacity(dark ? 0.4 : 0.1), radius: 14, y: 6)
                    .opacity(on ? 1 : 0)
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.16 : 0.9), .clear], startPoint: .top, endPoint: .center), lineWidth: 0.5)
                    .opacity(on ? 1 : 0)
            }
    }
}

private struct RowContent: View {
    let asset: Asset
    let pinned: Bool
    let compact: Bool
    let spotlit: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            AssetLogo(asset: asset, size: compact ? 24 : 28)
            VStack(alignment: .leading, spacing: compact ? 0 : 1) {
                HStack(spacing: 0) {
                    if pinned {
                        Circle()
                            .fill(Palette.gold)
                            .frame(width: 5, height: 5)
                            .padding(.trailing, 5)
                            .accessibilityLabel(L10n.text("已固定"))
                    }
                    Text(asset.label)
                        .font(.system(size: 13, weight: .semibold))
                        .layoutPriority(2)
                    if !spotlit {
                        LiveSessionBadge(assetID: asset.id, compact: compact, model: model)
                            .fixedSize()
                    }
                }
                if !compact {
                    Text(asset.displayName)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .layoutPriority(1)
            Spacer(minLength: 4)
            if !spotlit {
                LiveRowTrailing(assetID: asset.id, compact: compact, model: model)
                    .frame(width: compact ? 216 : 158, height: compact ? 26 : 38)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: compact ? 40 : 48)
        .contentShape(.rect)
    }
}

/// Self-observing pure-CALayer pill (`盘前` / `盘后` / `夜盘`) next to the asset ticker.
/// Zero SwiftUI invalidations or layout passes on 1-second quote ticks.
private struct LiveSessionBadge: NSViewRepresentable {
    let assetID: String
    let compact: Bool
    let model: AppModel

    func makeNSView(context: Context) -> LiveSessionBadgeNSView {
        LiveSessionBadgeNSView(
            assetID: assetID,
            compact: compact,
            model: model,
            scale: context.environment.displayScale
        )
    }

    func updateNSView(_ view: LiveSessionBadgeNSView, context: Context) {
        view.configure(assetID: assetID, compact: compact, scale: context.environment.displayScale)
    }
}

@MainActor
private final class LiveSessionBadgeNSView: NSView, LiveRefreshable {
    private struct BadgeKey: Equatable {
        let text: String?
        let isDark: Bool
        let compact: Bool
        let scale: CGFloat
    }

    private var assetID: String
    private var compact: Bool
    private let model: AppModel
    private var displayScale: CGFloat
    private var lastKey: BadgeKey?
    private var cachedSize: CGSize = .zero

    private let bgLayer = CALayer()
    private let textLayer = CATextLayer()

    init(assetID: String, compact: Bool, model: AppModel, scale: CGFloat) {
        self.assetID = assetID
        self.compact = compact
        self.model = model
        self.displayScale = max(1, scale)
        super.init(frame: .zero)
        wantsLayer = true
        textLayer.contentsScale = self.displayScale
        textLayer.alignmentMode = .center
        bgLayer.addSublayer(textLayer)
        bgLayer.isHidden = true
        layer?.addSublayer(bgLayer)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        observeAndUpdate()
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var intrinsicContentSize: NSSize { cachedSize }

    func configure(assetID: String, compact: Bool, scale: CGFloat) {
        let s = max(1, scale)
        guard self.assetID != assetID || self.compact != compact || self.displayScale != s else { return }
        self.assetID = assetID
        self.compact = compact
        self.displayScale = s
        LiveRefreshScheduler.shared.schedule(self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastKey = nil
        LiveRefreshScheduler.shared.schedule(self)
    }

    func performCoalescedRefresh() {
        observeAndUpdate()
    }

    private func observeAndUpdate() {
        let state = withObservationTracking {
            let quote = model.market.quote(for: assetID)
            let extendedHours = model.preferences.showsExtendedHours
            let showBadges = model.preferences.showsSessionBadges
            return (quote, extendedHours, showBadges)
        } onChange: { [weak self] in
            if let self { LiveRefreshScheduler.enqueue(self) }
        }

        let (quote, extendedHours, showBadges) = state
        let display = quote?.display(extendedHours: extendedHours)
        let text: String? = (showBadges && display?.isExtended == true) ? display?.session.label : nil
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let key = BadgeKey(text: text, isDark: isDark, compact: compact, scale: displayScale)
        guard key != lastKey else { return }
        lastKey = key

        let nextSize: CGSize
        if let text {
            let colors = ThemeColors.forAppearance(effectiveAppearance)
            let fontSize: CGFloat = compact ? 9 : 9.5
            let font = FontCache.font(size: fontSize, weight: .medium, rounded: false, monospacedDigits: false)
            let attr = NSAttributedString(string: text, attributes: [.font: font])
            let line = CTLineCreateWithAttributedString(attr)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let tw = ceil(CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil)))
            let th = ceil(ascent + descent)
            let pillW = tw + 10
            let pillH = th + 2
            let leadingGap: CGFloat = 5

            bgLayer.isHidden = false
            bgLayer.backgroundColor = colors.captionBg
            bgLayer.cornerRadius = pillH / 2
            bgLayer.frame = CGRect(x: leadingGap, y: 0, width: pillW, height: pillH)
            textLayer.contentsScale = displayScale
            textLayer.font = font
            textLayer.fontSize = fontSize
            textLayer.foregroundColor = colors.secondary.cgColor
            textLayer.string = text
            textLayer.frame = CGRect(x: 5, y: font.pillTextY(height: pillH, scale: displayScale), width: tw + 1, height: th)
            nextSize = CGSize(width: leadingGap + pillW, height: pillH)
        } else {
            bgLayer.isHidden = true
            nextSize = .zero
        }

        if nextSize != cachedSize {
            cachedSize = nextSize
            invalidateIntrinsicContentSize()
        }
    }
}

/// Self-observing native trailing strip (Sparkline + Rolling Price + Rolling Change Pill).
/// Runs 100% in `CALayer`/`CAShapeLayer` + `GlyphAtlas`: zero SwiftUI updates, zero AppKit `draw(_:)`,
/// zero CPU backing-store rasterization on quote ticks!
private struct LiveRowTrailing: NSViewRepresentable {
    let assetID: String
    let compact: Bool
    let model: AppModel

    func makeNSView(context: Context) -> LiveRowTrailingNSView {
        LiveRowTrailingNSView(
            assetID: assetID,
            compact: compact,
            model: model,
            scale: context.environment.displayScale,
            reduceMotion: context.environment.accessibilityReduceMotion
        )
    }

    func updateNSView(_ view: LiveRowTrailingNSView, context: Context) {
        view.configure(
            assetID: assetID,
            compact: compact,
            scale: context.environment.displayScale,
            reduceMotion: context.environment.accessibilityReduceMotion
        )
    }
}

@MainActor
private final class LiveRowTrailingNSView: NSView, LiveRefreshable {
    private static let decimalSep: Character = Character(Locale.current.decimalSeparator ?? ".")

    private var assetID: String
    private var compact: Bool
    private let model: AppModel
    private var displayScale: CGFloat
    private var reduceMotion: Bool
    private var lastPrice: Double?
    private var lastBoundsSize: CGSize = .zero
    private var lastSparkKey: SparkKey?
    private var pendingInitial = true

    private struct SparkKey: Equatable {
        let data: SparklineData?
        let price: Double?
        let reference: Double?
        let rect: CGRect
        let colorRGBA: UInt32
    }

    // 100% pure CALayer/CAShapeLayer hierarchy — ZERO NSView subviews, so updating frames
    // NEVER marks NSView.needsLayout and NEVER triggers 15-level NSWindow._layoutViewTree!
    private let sparkContainer = CALayer()
    private let refLineLayer = CAShapeLayer()
    private let fillGradLayer = CAGradientLayer()
    private let fillMaskLayer = CAShapeLayer()
    private let strokeLayer = CAShapeLayer()
    private let endDotLayer = CAShapeLayer()
    private let pulseLayer = CAShapeLayer()

    private let priceLayer = RollingTextLayer()
    private let pillBgLayer = CALayer()
    private let changeLayer = RollingTextLayer()

    init(assetID: String, compact: Bool, model: AppModel, scale: CGFloat, reduceMotion: Bool) {
        self.assetID = assetID
        self.compact = compact
        self.model = model
        self.displayScale = max(1, scale)
        self.reduceMotion = reduceMotion
        super.init(frame: .zero)
        wantsLayer = true
        setupLayers()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        observeAndUpdate(initial: true)
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func setupLayers() {
        guard let root = layer else { return }

        refLineLayer.fillColor = nil
        refLineLayer.lineWidth = 0.75
        refLineLayer.lineDashPattern = [1.5, 2.5]
        sparkContainer.addSublayer(refLineLayer)

        fillGradLayer.mask = fillMaskLayer
        fillGradLayer.startPoint = CGPoint(x: 0.5, y: 0)
        fillGradLayer.endPoint = CGPoint(x: 0.5, y: 1)
        sparkContainer.addSublayer(fillGradLayer)

        strokeLayer.fillColor = nil
        strokeLayer.lineWidth = 1.5
        strokeLayer.lineCap = .round
        strokeLayer.lineJoin = .round
        sparkContainer.addSublayer(strokeLayer)

        endDotLayer.path = CGPath(ellipseIn: CGRect(x: -2, y: -2, width: 4, height: 4), transform: nil)
        endDotLayer.isHidden = true
        sparkContainer.addSublayer(endDotLayer)

        pulseLayer.path = CGPath(ellipseIn: CGRect(x: -4.5, y: -4.5, width: 9, height: 9), transform: nil)
        pulseLayer.opacity = 0
        sparkContainer.addSublayer(pulseLayer)

        root.addSublayer(sparkContainer)
        root.addSublayer(pillBgLayer)
        root.addSublayer(priceLayer)
        root.addSublayer(changeLayer)
    }

    func configure(assetID: String, compact: Bool, scale: CGFloat, reduceMotion: Bool) {
        let changed = self.assetID != assetID || self.compact != compact || self.displayScale != max(1, scale) || self.reduceMotion != reduceMotion
        guard changed else { return }
        let switchedAsset = self.assetID != assetID
        self.assetID = assetID
        self.compact = compact
        self.displayScale = max(1, scale)
        self.reduceMotion = reduceMotion
        if switchedAsset {
            lastPrice = nil
            lastSparkKey = nil
            pendingInitial = true
        }
        LiveRefreshScheduler.shared.schedule(self)
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastBoundsSize else { return }
        lastBoundsSize = bounds.size
        pendingInitial = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        observeAndUpdate(initial: true)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastSparkKey = nil
        pendingInitial = true
        LiveRefreshScheduler.shared.schedule(self)
    }

    func performCoalescedRefresh() {
        let isInitial = pendingInitial
        pendingInitial = false
        observeAndUpdate(initial: isInitial)
    }

    private func observeAndUpdate(initial: Bool) {
        let state = withObservationTracking {
            let quote = model.market.quote(for: assetID)
            let spark = model.sparklineData(assetID)
            let redUp = model.preferences.redUp
            let smart = model.preferences.precision == .smart
            let extendedHours = model.preferences.showsExtendedHours
            return (quote, spark, redUp, smart, extendedHours)
        } onChange: { [weak self] in
            if let self { LiveRefreshScheduler.enqueue(self) }
        }
        apply(quote: state.0, spark: state.1, redUp: state.2, smart: state.3, extendedHours: state.4, initial: initial)
    }

    private func apply(quote: Quote?, spark: SparklineData?, redUp: Bool, smart: Bool, extendedHours: Bool, initial: Bool) {
        let colors = ThemeColors.forAppearance(effectiveAppearance)
        let display = quote?.display(extendedHours: extendedHours)
        let changeVal = display?.change ?? spark.map { ($0.values.last ?? 0) - ($0.values.first ?? 0) } ?? 0
        let sparkColor = colors.trend(changeVal, redUp: redUp)

        if let quote, let display {
            let text = PriceText.string(display.price, scale: quote.priceScale, smart: smart)
            let dimmedFrom = text.firstIndex(of: Self.decimalSep).map { text.distance(from: text.startIndex, to: $0) } ?? Int.max
            priceLayer.update(
                text: text,
                value: display.price,
                dimmedFrom: dimmedFrom,
                animates: !initial,
                reduceMotion: reduceMotion,
                fontSize: 13,
                fontWeight: .medium,
                rounded: true,
                color: colors.label,
                scale: displayScale
            )
        } else {
            priceLayer.update(
                text: "—",
                value: 0,
                dimmedFrom: Int.max,
                animates: false,
                reduceMotion: reduceMotion,
                fontSize: 13,
                fontWeight: .medium,
                rounded: true,
                color: colors.tertiary,
                scale: displayScale
            )
        }

        let pctVal = display?.changePercent ?? 0
        let pctText = display.map { PriceText.percent($0.changePercent) } ?? "—"
        let pillTextColor = display == nil ? colors.tertiary : colors.trend(pctVal, redUp: redUp)
        changeLayer.update(
            text: pctText,
            value: pctVal,
            dimmedFrom: Int.max,
            animates: !initial,
            reduceMotion: reduceMotion,
            fontSize: 11,
            fontWeight: .semibold,
            rounded: true,
            color: pillTextColor,
            scale: displayScale
        )

        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }

        let pillW = max(62, changeLayer.contentWidth + 10)
        let pillH = changeLayer.contentHeight + 4
        let priceW = priceLayer.contentWidth
        let priceH = priceLayer.contentHeight
        let pillBg = display == nil ? colors.clear : colors.trendPillBg(pctVal, redUp: redUp)

        let sparkH: CGFloat = compact ? 20 : 24
        let sparkRect: CGRect
        if compact {
            let pillX = w - pillW
            let pillY = ((h - pillH) / 2).rounded()
            pillBgLayer.frame = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            pillBgLayer.cornerRadius = pillH / 2
            pillBgLayer.backgroundColor = pillBg
            changeLayer.frame = CGRect(
                x: (pillX + (pillW - changeLayer.contentWidth) / 2).rounded(),
                y: (pillY + 2).rounded(),
                width: changeLayer.contentWidth,
                height: changeLayer.contentHeight
            )
            let priceX = pillX - 8 - priceW
            priceLayer.frame = CGRect(x: priceX, y: ((h - priceH) / 2).rounded(), width: priceW, height: priceH)
            sparkRect = CGRect(x: 0, y: ((h - sparkH) / 2).rounded(), width: 64, height: sparkH)
        } else {
            let totalRightH = priceH + 3 + pillH
            let topY = ((h - totalRightH) / 2).rounded()
            priceLayer.frame = CGRect(x: w - priceW, y: topY, width: priceW, height: priceH)
            let pillX = w - pillW
            let pillY = topY + priceH + 3
            pillBgLayer.frame = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            pillBgLayer.cornerRadius = pillH / 2
            pillBgLayer.backgroundColor = pillBg
            changeLayer.frame = CGRect(
                x: (pillX + (pillW - changeLayer.contentWidth) / 2).rounded(),
                y: (pillY + 2).rounded(),
                width: changeLayer.contentWidth,
                height: changeLayer.contentHeight
            )
            sparkRect = CGRect(x: 0, y: ((h - sparkH) / 2).rounded(), width: 64, height: sparkH)
        }

        let key = SparkKey(data: spark, price: display?.price, reference: display?.reference, rect: sparkRect, colorRGBA: sparkColor.rgba)
        if key != lastSparkKey {
            lastSparkKey = key
            updateSparklineLayers(
                data: spark,
                livePrice: display?.price,
                reference: display?.reference,
                rect: sparkRect,
                strokeCG: sparkColor.cgColor,
                fillTopCG: colors.trendSparkTop(changeVal, redUp: redUp),
                refCG: colors.refLine
            )
        }

        let priceChanged = !initial && display?.price != nil && lastPrice != nil && display?.price != lastPrice
        lastPrice = display?.price
        if priceChanged && !reduceMotion && !endDotLayer.isHidden {
            pulseLayer.position = endDotLayer.position
            pulseLayer.fillColor = sparkColor.cgColor
            pulseLayer.removeAnimation(forKey: "pulse")
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.35
            fade.toValue = 0.0
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.7
            scale.toValue = 1.1
            let group = CAAnimationGroup()
            group.animations = [fade, scale]
            group.duration = 0.35
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pulseLayer.add(group, forKey: "pulse")
        }
    }

    private func updateSparklineLayers(
        data: SparklineData?,
        livePrice: Double?,
        reference: Double?,
        rect: CGRect,
        strokeCG: CGColor,
        fillTopCG: CGColor,
        refCG: CGColor
    ) {
        sparkContainer.frame = rect
        guard let data, data.values.count > 1 else {
            refLineLayer.path = nil
            strokeLayer.path = nil
            fillMaskLayer.path = nil
            endDotLayer.isHidden = true
            return
        }

        let count = data.values.count
        let lastVal = livePrice ?? data.values[count - 1]
        var low = Swift.min(data.min, lastVal)
        var high = Swift.max(data.max, lastVal)
        if let reference, reference > low - (high - low), reference < high + (high - low) {
            low = Swift.min(low, reference)
            high = Swift.max(high, reference)
        }
        let span = Swift.max(high - low, abs(high) * 0.0005, .leastNonzeroMagnitude)
        let inset: CGFloat = 3
        let drawH = rect.height - inset * 2
        let drawW = rect.width - inset
        let invSpan = 1.0 / span
        let invCount = drawW / CGFloat(count - 1)

        @inline(__always)
        func yCoord(_ value: Double) -> CGFloat {
            inset + drawH * (1 - CGFloat((value - low) * invSpan))
        }

        if let reference {
            let refY = yCoord(reference)
            let rp = CGMutablePath()
            rp.move(to: CGPoint(x: 0, y: refY))
            rp.addLine(to: CGPoint(x: rect.width, y: refY))
            refLineLayer.frame = sparkContainer.bounds
            refLineLayer.path = rp
            refLineLayer.strokeColor = refCG
        } else {
            refLineLayer.path = nil
        }

        let linePath = CGMutablePath()
        linePath.move(to: CGPoint(x: 0, y: yCoord(data.values[0])))
        var endX: CGFloat = 0
        var endY = yCoord(data.values[0])
        for i in 1..<count {
            let v = (i == count - 1) ? lastVal : data.values[i]
            let x = CGFloat(i) * invCount
            let y = yCoord(v)
            linePath.addLine(to: CGPoint(x: x, y: y))
            endX = x
            endY = y
        }

        strokeLayer.frame = sparkContainer.bounds
        strokeLayer.path = linePath
        strokeLayer.strokeColor = strokeCG

        if let fillPath = linePath.mutableCopy() {
            fillPath.addLine(to: CGPoint(x: endX, y: rect.height))
            fillPath.addLine(to: CGPoint(x: 0, y: rect.height))
            fillPath.closeSubpath()
            fillMaskLayer.frame = sparkContainer.bounds
            fillMaskLayer.path = fillPath
        }
        fillGradLayer.frame = sparkContainer.bounds
        fillGradLayer.colors = [fillTopCG as Any, NSColor.clear.cgColor as Any]

        endDotLayer.fillColor = strokeCG
        endDotLayer.position = CGPoint(x: endX, y: endY)
        endDotLayer.isHidden = false
    }
}

struct RowMenu: View {
    let asset: Asset
    @Environment(AppModel.self) private var model

    var body: some View {
        let pinned = model.isPinned(asset.id)
        Button(L10n.text(pinned ? "从状态栏取消固定" : "固定到状态栏"), systemImage: pinned ? "pin.slash" : "pin") {
            model.togglePin(asset.id)
        }
        Button(L10n.text("置顶"), systemImage: "arrow.up.to.line") { model.moveToTop(asset.id) }
            .disabled(model.preferences.watchlist.first?.id == asset.id)
        if asset.currencyPair != nil {
            Button(L10n.text("送入换算"), systemImage: "arrow.left.arrow.right") { model.sendToConverter(asset) }
        }
        Button(L10n.text("在 TradingView 中打开"), systemImage: "arrow.up.forward.app") { model.openTradingView(asset.id) }
        Button(L10n.text("拷贝价格"), systemImage: "doc.on.doc") { model.copyPrice(asset) }
            .disabled(model.market.quote(for: asset.id) == nil)
        Divider()
        Button(L10n.text("移除"), systemImage: "trash", role: .destructive) { model.remove(asset.id) }
    }
}
