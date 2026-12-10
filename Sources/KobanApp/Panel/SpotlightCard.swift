import AppKit
import CoreText
import KobanCore
import Observation
import SwiftUI

/// Isolated scrub state so hovering across 400 candles updates ONLY `LiveHeroNSView` and the chart's
/// hardware crosshair `CALayer` — zero SwiftUI re-evaluation anywhere in `SpotlightCard`.
@MainActor
@Observable
private final class ScrubState {
    var candle: Candle?
}

/// A row lifted into the spotlight: hero price, range, chart, the day's range, and actions.
struct SpotlightCard: View {
    let asset: Asset

    @Environment(AppModel.self) private var model
    @State private var range: ChartRange = .day
    @State private var scrub = ScrubState()

    var body: some View {
        // Notice: `SpotlightCard` intentionally does NOT observe `market.quote(for:)`!
        // `LiveHero`, `PriceChart`, and `LiveDayRangeBar` each observe the asset's `QuoteSlot` natively,
        // so 1-second quote ticks cause ZERO SwiftUI ViewGraph/DisplayList/NSHostingView layout passes!
        let state = model.chart(asset.id, range) ?? .loading
        VStack(alignment: .leading, spacing: 12) {
            LiveHero(assetID: asset.id, range: range, scrub: scrub, model: model)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
            SegmentCapsule(values: model.preferences.chartRanges, title: \.title, selection: $range)
                .accessibilityLabel(L10n.text("时间范围"))
            Group {
                switch state {
                case .loading:
                    ChartSkeleton()
                case .failed:
                    ChartMessage(text: L10n.text("图表载入失败"), retry: reload)
                case .loaded(let candles) where candles.count < 2:
                    ChartMessage(text: L10n.text("暂无图表数据"), retry: reload)
                case .loaded(let candles):
                    PriceChart(
                        assetID: asset.id,
                        baseCandles: candles,
                        range: range,
                        scrub: scrub,
                        model: model
                    )
                }
            }
            .frame(height: 150)
            LiveDayRangeBar(assetID: asset.id, model: model)
                .frame(maxWidth: .infinity)
                .frame(height: 33)
                .accessibilityElement()
                .accessibilityAddTraits(.isStaticText)
                .modifier(LiveAccessibility { dayRange })
            Actions(asset: asset, range: range)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .padding(.top, 2)
        .task(id: range) {
            scrub.candle = nil
            await model.loadChart(asset.id, range)
        }
        .onAppear { range = model.debug.range ?? model.preferences.defaultRange }
        .onChange(of: model.preferences.chartRanges) { _, ranges in
            if !ranges.contains(range) { range = model.preferences.defaultRange }
        }
    }

    private func reload() {
        Task { await model.loadChart(asset.id, range, force: true) }
    }

    /// The day's figures as VoiceOver reads them: `最低 1, 最高 2, 开盘 3, 昨收 4`.
    private var dayRange: String? {
        guard let quote = model.market.quote(for: asset.id) else { return nil }
        let smart = model.preferences.precision == .smart
        return [("最低", quote.low), ("最高", quote.high), ("开盘", quote.open), ("昨收", quote.previousClose)]
            .compactMap { title, value in value.map { "\(L10n.text(title)) \(PriceText.string($0, scale: quote.priceScale, smart: smart))" } }
            .joined(separator: ", ")
    }
}

// MARK: Native Self-Observing Hero

private struct LiveHero: NSViewRepresentable {
    let assetID: String
    let range: ChartRange
    let scrub: ScrubState
    let model: AppModel

    func makeNSView(context: Context) -> LiveHeroNSView {
        LiveHeroNSView(
            assetID: assetID,
            range: range,
            scrub: scrub,
            model: model,
            scale: context.environment.displayScale,
            reduceMotion: context.environment.accessibilityReduceMotion
        )
    }

    func updateNSView(_ view: LiveHeroNSView, context: Context) {
        view.configure(
            assetID: assetID,
            range: range,
            scale: context.environment.displayScale,
            reduceMotion: context.environment.accessibilityReduceMotion
        )
    }
}

@MainActor
private final class LiveHeroNSView: NSView, LiveRefreshable {
    private static let decimalSep: Character = Character(Locale.current.decimalSeparator ?? ".")

    private var assetID: String
    private var range: ChartRange
    private let scrub: ScrubState
    private let model: AppModel
    private var displayScale: CGFloat
    private var reduceMotion: Bool
    private var pendingInitial = true
    private var lastCaptionKey: (String?, Bool)?
    private var lastRegularKey: (String?, Bool)?
    private var showsRegularSummary = false

    private let priceLayer = RollingTextLayer()
    private let changeLayer = RollingTextLayer()
    private let captionBgLayer = CALayer()
    private let captionTextLayer = CATextLayer()
    private let regularSummaryLayer = CATextLayer()

    init(assetID: String, range: ChartRange, scrub: ScrubState, model: AppModel, scale: CGFloat, reduceMotion: Bool) {
        self.assetID = assetID
        self.range = range
        self.scrub = scrub
        self.model = model
        self.displayScale = max(1, scale)
        self.reduceMotion = reduceMotion
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(priceLayer)
        layer?.addSublayer(changeLayer)
        captionTextLayer.contentsScale = self.displayScale
        captionTextLayer.alignmentMode = .center
        captionBgLayer.addSublayer(captionTextLayer)
        captionBgLayer.isHidden = true
        layer?.addSublayer(captionBgLayer)
        regularSummaryLayer.contentsScale = self.displayScale
        regularSummaryLayer.truncationMode = .end
        regularSummaryLayer.isHidden = true
        layer?.addSublayer(regularSummaryLayer)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        observeAndUpdate(initial: true)
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: showsRegularSummary ? 72 : 54)
    }

    override func layout() {
        super.layout()
        if !regularSummaryLayer.isHidden, bounds.width > 0 {
            var f = regularSummaryLayer.frame
            if f.width != bounds.width {
                f.size.width = bounds.width
                regularSummaryLayer.frame = f
            }
        }
    }

    func configure(assetID: String, range: ChartRange, scale: CGFloat, reduceMotion: Bool) {
        let changed = self.assetID != assetID || self.range != range || self.displayScale != max(1, scale) || self.reduceMotion != reduceMotion
        guard changed else { return }
        if self.assetID != assetID || self.range != range {
            pendingInitial = true
            lastCaptionKey = nil
            lastRegularKey = nil
        }
        self.assetID = assetID
        self.range = range
        self.displayScale = max(1, scale)
        self.reduceMotion = reduceMotion
        LiveRefreshScheduler.shared.schedule(self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        pendingInitial = true
        lastCaptionKey = nil
        lastRegularKey = nil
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
            let hover = scrub.candle
            let firstClose: Double?
            if case .loaded(let candles)? = model.chart(assetID, range) {
                firstClose = candles.first?.close
            } else {
                firstClose = nil
            }
            let redUp = model.preferences.redUp
            let smart = model.preferences.precision == .smart
            let showBadges = model.preferences.showsSessionBadges
            let extendedHours = model.preferences.showsExtendedHours
            return (quote, hover, firstClose, redUp, smart, showBadges, extendedHours)
        } onChange: { [weak self] in
            if let self { LiveRefreshScheduler.enqueue(self) }
        }

        let (quote, hover, firstClose, redUp, smart, showBadges, extendedHours) = state
        let colors = ThemeColors.forAppearance(effectiveAppearance)
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let scale = quote?.priceScale ?? 100
        let display = quote?.display(extendedHours: extendedHours)

        let price: Double?
        let change: Double?
        let percent: Double?
        if let hover {
            price = hover.close
            let reference = range == .day ? (display?.reference ?? firstClose) : firstClose
            change = reference.map { hover.close - $0 }
            percent = change.flatMap { ch in reference.map { $0 == 0 ? 0 : ch / $0 * 100 } }
        } else if range == .day {
            price = display?.price
            change = display?.change
            percent = display?.changePercent
        } else {
            price = display?.price
            let reference = firstClose
            change = price.flatMap { p in reference.map { p - $0 } } ?? display?.change
            percent = change.flatMap { ch in reference.map { $0 == 0 ? 0 : ch / $0 * 100 } } ?? display?.changePercent
        }

        if let price {
            let text = PriceText.string(price, scale: scale, smart: smart)
            let dimmedFrom = text.firstIndex(of: Self.decimalSep).map { text.distance(from: text.startIndex, to: $0) } ?? Int.max
            priceLayer.update(
                text: text,
                value: price,
                dimmedFrom: dimmedFrom,
                animates: !initial && hover == nil,
                reduceMotion: reduceMotion,
                fontSize: 28,
                fontWeight: .semibold,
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
                fontSize: 28,
                fontWeight: .semibold,
                rounded: true,
                color: colors.tertiary,
                scale: displayScale
            )
        }

        let priceH = priceLayer.contentHeight
        priceLayer.frame = CGRect(x: 0, y: 0, width: priceLayer.contentWidth, height: priceH)

        let rowY = priceH + 3
        var nextX: CGFloat = 0
        if let change, let percent {
            changeLayer.isHidden = false
            changeLayer.update(
                text: "\(Format.change(change, scale: scale, smart: smart))  \(PriceText.percent(percent))",
                value: change,
                dimmedFrom: Int.max,
                animates: false,
                reduceMotion: reduceMotion,
                fontSize: 13,
                fontWeight: .semibold,
                rounded: true,
                color: colors.trend(change, redUp: redUp),
                scale: displayScale
            )
            changeLayer.frame = CGRect(x: 0, y: rowY, width: changeLayer.contentWidth, height: changeLayer.contentHeight)
            nextX = changeLayer.contentWidth + 7
        } else {
            changeLayer.isHidden = true
        }

        let caption: String?
        if let hover {
            let style: Date.FormatStyle = range.isIntraday
                ? .dateTime.hour().minute()
                : range == .week ? .dateTime.month().day().hour().minute() : .dateTime.year().month().day()
            caption = hover.time.formatted(style)
        } else if showBadges, let status = quote?.statusCaption(extendedHours: extendedHours) {
            caption = status
        } else {
            caption = range == .day ? nil : range.title
        }

        if let caption {
            let capKey = (caption, isDark)
            if lastCaptionKey?.0 != capKey.0 || lastCaptionKey?.1 != capKey.1 {
                lastCaptionKey = capKey
                let capFont = FontCache.font(size: 11, weight: .medium, rounded: false, monospacedDigits: true)
                let attr = NSAttributedString(string: caption, attributes: [.font: capFont])
                let line = CTLineCreateWithAttributedString(attr)
                var ascent: CGFloat = 0, descent: CGFloat = 0
                let tw = ceil(CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil)))
                let th = ceil(ascent + descent)
                let pillW = tw + 12
                let pillH = th + 2
                let pillY = rowY + max(0, (changeLayer.contentHeight - pillH) / 2).rounded()

                captionBgLayer.isHidden = false
                captionBgLayer.backgroundColor = colors.captionBg
                captionBgLayer.cornerRadius = pillH / 2
                captionBgLayer.frame = CGRect(x: nextX, y: pillY, width: pillW, height: pillH)
                captionTextLayer.contentsScale = displayScale
                captionTextLayer.font = capFont
                captionTextLayer.fontSize = 11
                captionTextLayer.foregroundColor = colors.secondary.cgColor
                captionTextLayer.string = caption
                captionTextLayer.frame = CGRect(x: 6, y: capFont.pillTextY(height: pillH, scale: displayScale), width: tw + 2, height: th)
            } else {
                // Only update X if change text width shifted.
                var f = captionBgLayer.frame
                if f.origin.x != nextX {
                    f.origin.x = nextX
                    captionBgLayer.frame = f
                }
            }
        } else {
            lastCaptionKey = nil
            captionBgLayer.isHidden = true
        }

        let regularText: String?
        if let quote, let display, display.isExtended, range == .day {
            let closeStr = PriceText.string(quote.price, scale: scale, smart: smart)
            regularText = "\(L10n.format("收盘 %@", closeStr))  \(Format.change(quote.change, scale: scale, smart: smart))  \(PriceText.percent(quote.changePercent))"
        } else {
            regularText = nil
        }

        let nextShowsRegular = regularText != nil
        if let regularText {
            let regKey = (regularText, isDark)
            let regY = rowY + max(changeLayer.contentHeight, 16) + 4
            let regW = bounds.width > 0 ? bounds.width : 330
            if lastRegularKey?.0 != regKey.0 || lastRegularKey?.1 != regKey.1 {
                lastRegularKey = regKey
                let regFont = FontCache.font(size: 11, weight: .medium, rounded: true, monospacedDigits: true)
                regularSummaryLayer.isHidden = false
                regularSummaryLayer.contentsScale = displayScale
                regularSummaryLayer.font = regFont
                regularSummaryLayer.fontSize = 11
                regularSummaryLayer.foregroundColor = colors.secondary.cgColor
                regularSummaryLayer.string = regularText
                regularSummaryLayer.frame = CGRect(x: 0, y: regY, width: regW, height: 15)
            } else if regularSummaryLayer.frame.origin.y != regY || regularSummaryLayer.frame.width != regW {
                regularSummaryLayer.frame = CGRect(x: 0, y: regY, width: regW, height: 15)
            }
        } else {
            lastRegularKey = nil
            regularSummaryLayer.isHidden = true
        }

        if nextShowsRegular != showsRegularSummary {
            showsRegularSummary = nextShowsRegular
            invalidateIntrinsicContentSize()
        }
    }
}

// MARK: Range Capsule

/// The neutral range capsule: the selected range sits on a raised pill, no accent colour.
/// A row of choices in a capsule, the chosen one raised: chart ranges, search filters.
struct SegmentCapsule<Value: Hashable>: View {
    let values: [Value]
    let title: (Value) -> String
    @Binding var selection: Value
    @Namespace private var namespace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { value in
                let selected = value == selection
                Button {
                    withAnimation(Motion.spring) { selection = value }
                } label: {
                    Text(title(value))
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(.white.opacity(colorScheme == .dark ? 0.14 : 1))
                                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.3 : 0.1), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "range", in: namespace)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.primary.opacity(0.06), in: .capsule)
        .accessibilityElement(children: .contain)
    }
}

// MARK: Native Self-Observing Day Range Bar (eliminates 60 Hz SwiftUI spring animation!)

/// `最低 ──●── 最高`: where the price sits in the day, with the open and yesterday's close beside it.
private struct LiveDayRangeBar: NSViewRepresentable {
    let assetID: String
    let model: AppModel

    func makeNSView(context: Context) -> LiveDayRangeNSView {
        LiveDayRangeNSView(
            assetID: assetID,
            model: model,
            scale: context.environment.displayScale,
            reduceMotion: context.environment.accessibilityReduceMotion
        )
    }

    func updateNSView(_ view: LiveDayRangeNSView, context: Context) {
        view.configure(assetID: assetID, scale: context.environment.displayScale, reduceMotion: context.environment.accessibilityReduceMotion)
    }
}

@MainActor
private final class LiveDayRangeNSView: NSView, LiveRefreshable {
    private var assetID: String
    private let model: AppModel
    private var displayScale: CGFloat
    private var reduceMotion: Bool
    private var lastBoundsSize: CGSize = .zero
    private var pendingInitial = true
    private var cachedLeftColW: CGFloat = 0

    private let trackLayer = CAGradientLayer()
    private let dotLayer = CALayer()
    private let dotInnerLayer = CALayer()
    private let lowLabel = CATextLayer()
    private let lowValue = CATextLayer()
    private let highLabel = CATextLayer()
    private let highValue = CATextLayer()
    private let openLabel = CATextLayer()
    private let openValue = CATextLayer()
    private let closeLabel = CATextLayer()
    private let closeValue = CATextLayer()

    private var lastFractionX: CGFloat?
    private var lastTextKey: TextKey?

    private struct TextKey: Equatable {
        let low: String
        let high: String
        let open: String
        let prev: String
        let redUp: Bool
        let isDark: Bool
        let width: CGFloat
    }

    init(assetID: String, model: AppModel, scale: CGFloat, reduceMotion: Bool) {
        self.assetID = assetID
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

        trackLayer.startPoint = CGPoint(x: 0, y: 0.5)
        trackLayer.endPoint = CGPoint(x: 1, y: 0.5)
        trackLayer.cornerRadius = 2
        root.addSublayer(trackLayer)

        dotLayer.bounds = CGRect(x: 0, y: 0, width: 11, height: 11)
        dotLayer.cornerRadius = 5.5
        dotLayer.backgroundColor = NSColor.white.cgColor
        dotLayer.shadowColor = NSColor.black.cgColor
        dotLayer.shadowOpacity = 0.3
        dotLayer.shadowRadius = 1.5
        dotLayer.shadowOffset = CGSize(width: 0, height: -0.5)
        dotLayer.isHidden = true

        dotInnerLayer.frame = CGRect(x: 2.5, y: 2.5, width: 6, height: 6)
        dotInnerLayer.cornerRadius = 3
        dotLayer.addSublayer(dotInnerLayer)
        root.addSublayer(dotLayer)

        let titleFont = FontCache.font(size: 10, weight: .medium, rounded: false, monospacedDigits: false)
        let numFont = FontCache.font(size: 11, weight: .medium, rounded: true, monospacedDigits: true)
        for (l, str) in [(lowLabel, L10n.text("最低")), (highLabel, L10n.text("最高")), (openLabel, L10n.text("开盘")), (closeLabel, L10n.text("昨收"))] {
            l.font = titleFont
            l.fontSize = 10
            l.string = str
            l.contentsScale = displayScale
            root.addSublayer(l)
        }
        for v in [lowValue, highValue, openValue, closeValue] {
            v.font = numFont
            v.fontSize = 11
            v.contentsScale = displayScale
            root.addSublayer(v)
        }
        highValue.alignmentMode = .right
        highLabel.alignmentMode = .right
        openValue.alignmentMode = .right
        closeValue.alignmentMode = .right
    }

    func configure(assetID: String, scale: CGFloat, reduceMotion: Bool) {
        let changed = self.assetID != assetID || self.displayScale != max(1, scale) || self.reduceMotion != reduceMotion
        guard changed else { return }
        if self.assetID != assetID { lastFractionX = nil; lastTextKey = nil; pendingInitial = true }
        self.assetID = assetID
        self.displayScale = max(1, scale)
        self.reduceMotion = reduceMotion
        LiveRefreshScheduler.shared.schedule(self)
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastBoundsSize else { return }
        lastBoundsSize = bounds.size
        lastTextKey = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        observeAndUpdate(initial: true)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastTextKey = nil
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
            let redUp = model.preferences.redUp
            let smart = model.preferences.precision == .smart
            let extendedHours = model.preferences.showsExtendedHours
            return (quote, redUp, smart, extendedHours)
        } onChange: { [weak self] in
            if let self { LiveRefreshScheduler.enqueue(self) }
        }

        let (quote, redUp, smart, extendedHours) = state
        let display = quote?.display(extendedHours: extendedHours)
        let w = bounds.width, h = bounds.height
        guard w > 40, h > 20 else { return }

        let scale = quote?.priceScale ?? 100
        let colors = ThemeColors.forAppearance(effectiveAppearance)
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let lowStr = quote?.low.map { PriceText.string($0, scale: scale, smart: smart) } ?? "—"
        let highStr = quote?.high.map { PriceText.string($0, scale: scale, smart: smart) } ?? "—"
        let openStr = quote?.open.map { PriceText.string($0, scale: scale, smart: smart) } ?? "—"
        let prevStr = quote?.previousClose.map { PriceText.string($0, scale: scale, smart: smart) } ?? "—"

        let textKey = TextKey(low: lowStr, high: highStr, open: openStr, prev: prevStr, redUp: redUp, isDark: isDark, width: w)
        if textKey != lastTextKey {
            lastTextKey = textKey
            let numFont = FontCache.font(size: 11, weight: .medium, rounded: true, monospacedDigits: true)
            let titleFont = FontCache.font(size: 10, weight: .medium, rounded: false, monospacedDigits: false)
            func measure(_ s: String, _ f: NSFont) -> CGFloat {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: f]))
                return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
            }

            let openTitleW = measure(L10n.text("开盘"), titleFont)
            let closeTitleW = measure(L10n.text("昨收"), titleFont)
            let openValW = measure(openStr, numFont)
            let closeValW = measure(prevStr, numFont)
            let rightColW = max(openTitleW + 6 + openValW, closeTitleW + 6 + closeValW)
            let leftColW = max(40, w - rightColW - 14)
            cachedLeftColW = leftColW

            let downCG = colors.trend(-1, redUp: redUp).nsColor.withAlphaComponent(0.35).cgColor
            let flatCG = colors.flat.nsColor.withAlphaComponent(0.25).cgColor
            let upCG = colors.trend(1, redUp: redUp).nsColor.withAlphaComponent(0.35).cgColor

            trackLayer.frame = CGRect(x: 0, y: 4, width: leftColW, height: 4)
            trackLayer.colors = [downCG as Any, flatCG as Any, upCG as Any]

            for l in [lowLabel, highLabel, openLabel, closeLabel] {
                l.foregroundColor = colors.secondary.cgColor
                l.contentsScale = displayScale
            }
            for (v, str, hasVal) in [(lowValue, lowStr, quote?.low != nil), (highValue, highStr, quote?.high != nil), (openValue, openStr, quote?.open != nil), (closeValue, prevStr, quote?.previousClose != nil)] {
                v.string = str
                v.foregroundColor = hasVal ? colors.label.cgColor : colors.tertiary.cgColor
                v.contentsScale = displayScale
            }

            let bottomY: CGFloat = 17
            let lowTitleW = measure(L10n.text("最低"), titleFont)
            let highTitleW = measure(L10n.text("最高"), titleFont)
            let lowValW = measure(lowStr, numFont)
            let highValW = measure(highStr, numFont)
            lowLabel.frame = CGRect(x: 0, y: bottomY + 1, width: lowTitleW + 2, height: 13)
            lowValue.frame = CGRect(x: lowTitleW + 4, y: bottomY, width: lowValW + 2, height: 14)
            highLabel.frame = CGRect(x: leftColW - highTitleW - 2, y: bottomY + 1, width: highTitleW + 2, height: 13)
            highValue.frame = CGRect(x: leftColW - highTitleW - 4 - highValW - 2, y: bottomY, width: highValW + 2, height: 14)

            let rightX = w - rightColW
            openLabel.frame = CGRect(x: rightX, y: 1, width: openTitleW + 2, height: 13)
            openValue.frame = CGRect(x: w - openValW - 2, y: 0, width: openValW + 2, height: 14)
            closeLabel.frame = CGRect(x: rightX, y: bottomY + 1, width: closeTitleW + 2, height: 13)
            closeValue.frame = CGRect(x: w - closeValW - 2, y: bottomY, width: closeValW + 2, height: 14)
        }

        dotInnerLayer.backgroundColor = colors.trend(display?.change ?? 0, redUp: redUp).cgColor
        if let low = quote?.low, let high = quote?.high, let price = display?.price, high > low {
            let fraction = min(1, max(0, (price - low) / (high - low)))
            let targetX = 5.5 + CGFloat(fraction) * max(0, cachedLeftColW - 11)
            dotLayer.isHidden = false
            if let prevX = lastFractionX, !initial, !reduceMotion, abs(targetX - prevX) >= 0.5 {
                let spring = CASpringAnimation(keyPath: "position.x")
                spring.fromValue = prevX
                spring.toValue = targetX
                spring.mass = 1
                spring.stiffness = pow(2 * .pi / (0.26 * Motion.slowdown), 2)
                spring.damping = 2 * 0.86 * sqrt(spring.stiffness)
                spring.duration = min(0.35 * Motion.slowdown, spring.settlingDuration)
                dotLayer.add(spring, forKey: "slide")
            }
            dotLayer.position = CGPoint(x: targetX, y: 6)
            lastFractionX = targetX
        } else {
            dotLayer.isHidden = true
            lastFractionX = nil
        }
    }
}

// MARK: Actions

/// Round icon buttons with tooltips; 移除 waits inside the … menu.
private struct Actions: View {
    let asset: Asset
    let range: ChartRange
    @Environment(AppModel.self) private var model

    var body: some View {
        let pinned = model.isPinned(asset.id)
        HStack(spacing: 8) {
            IconButton(title: L10n.text(pinned ? "从状态栏取消固定" : "固定到状态栏"), symbol: pinned ? "pin.fill" : "pin", tint: pinned ? Palette.gold : nil, bounce: pinned) {
                model.togglePin(asset.id)
            }
            if asset.currencyPair != nil {
                IconButton(title: L10n.text("送入换算"), symbol: "arrow.left.arrow.right") { model.sendToConverter(asset) }
            }
            IconButton(title: L10n.text("拷贝行情卡片"), symbol: "photo.on.rectangle.angled") {
                ShareCard.copy(asset: asset, range: range, model: model)
            }
            IconButton(title: L10n.text("在 TradingView 中打开"), symbol: "arrow.up.forward") { model.openTradingView(asset.id) }
            Spacer(minLength: 0)
            Menu {
                Button(L10n.text("置顶"), systemImage: "arrow.up.to.line") { model.moveToTop(asset.id) }
                Button(L10n.text("拷贝价格"), systemImage: "doc.on.doc") { model.copyPrice(asset) }
                Divider()
                Button(L10n.text("移除"), systemImage: "trash", role: .destructive) { model.remove(asset.id) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(.circle)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .capsuleLayer(radius: 15)
            .help(L10n.text("更多"))
            .accessibilityLabel(L10n.text("更多"))
        }
    }
}

struct IconButton: View {
    let title: String
    let symbol: String
    var tint: Color?
    var bounce = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary.opacity(0.8)))
                .symbolEffect(.bounce, value: bounce)
                .frame(width: 30, height: 30)
                .contentShape(.circle)
        }
        .buttonStyle(PressScale())
        .capsuleLayer(radius: 15, highlighted: hovering)
        .onHover { hovering in withAnimation(Motion.hover) { self.hovering = hovering } }
        .help(title)
        .accessibilityLabel(title)
    }
}

/// A light press: everything interactive dips slightly when pressed.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(Motion.hover, value: configuration.isPressed)
    }
}

// MARK: Native Self-Observing CoreGraphics + Core Animation Chart

/// High-performance line/area and candlestick chart backed by pure CoreGraphics + Core Animation.
/// Observes the live `QuoteSlot` directly, caches axes/gridlines so ticks never re-rasterize the
/// backing store when the Y-domain stays unchanged, and keeps scrubbing 100% off SwiftUI!
private struct PriceChart: View {
    let assetID: String
    let baseCandles: [Candle]
    let range: ChartRange
    let scrub: ScrubState
    let model: AppModel
    var interactive = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NativePriceChartRepresentable(
            assetID: assetID,
            baseCandles: baseCandles,
            range: range,
            chartStyle: model.preferences.chartStyle,
            interactive: interactive,
            reduceMotion: reduceMotion,
            debugScrub: model.debug.scrub,
            model: model,
            onScrub: { candle in
                if scrub.candle != candle { scrub.candle = candle }
            }
        )
        .accessibilityElement()
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(L10n.format("%@ 走势图", range.title))
    }

    /// Merges neighbouring bars so a candle stays wide enough to read.
    static func aggregate(_ candles: [Candle], to count: Int) -> [Candle] {
        guard candles.count > count else { return candles }
        let size = Int((Double(candles.count) / Double(count)).rounded(.up))
        var result: [Candle] = []
        result.reserveCapacity((candles.count + size - 1) / size)
        var start = 0
        while start < candles.count {
            let end = min(start + size, candles.count)
            let first = candles[start]
            var high = first.high
            var low = first.low
            var vol = 0.0
            for i in start..<end {
                let c = candles[i]
                if c.high > high { high = c.high }
                if c.low < low { low = c.low }
                vol += c.volume
            }
            result.append(Candle(time: first.time, open: first.open, high: high, low: low, close: candles[end - 1].close, volume: vol))
            start = end
        }
        return result
    }
}

private struct NativePriceChartRepresentable: NSViewRepresentable {
    let assetID: String
    let baseCandles: [Candle]
    let range: ChartRange
    let chartStyle: Preferences.ChartStyle
    let interactive: Bool
    let reduceMotion: Bool
    let debugScrub: Double?
    let model: AppModel
    let onScrub: (Candle?) -> Void

    func makeNSView(context: Context) -> NativePriceChartNSView {
        let view = NativePriceChartNSView(assetID: assetID, model: model)
        view.onScrub = onScrub
        view.configure(
            assetID: assetID,
            baseCandles: baseCandles,
            range: range,
            chartStyle: chartStyle,
            interactive: interactive,
            reduceMotion: reduceMotion,
            debugScrub: debugScrub
        )
        return view
    }

    func updateNSView(_ view: NativePriceChartNSView, context: Context) {
        view.onScrub = onScrub
        view.configure(
            assetID: assetID,
            baseCandles: baseCandles,
            range: range,
            chartStyle: chartStyle,
            interactive: interactive,
            reduceMotion: reduceMotion,
            debugScrub: debugScrub
        )
    }
}

@MainActor
private final class NativePriceChartNSView: NSView, LiveRefreshable {
    var onScrub: (Candle?) -> Void = { _ in }

    private var assetID: String
    private let model: AppModel
    private var baseCandles: [Candle] = []
    private var displayCandles: [Candle] = []
    private var range: ChartRange = .day
    private var previousClose: Double?
    private var chartStyle: Preferences.ChartStyle = .area
    private var trend = Trend()
    private var interactive = true
    private var reduceMotion = false
    private var debugScrub: Double?
    private var lastSeriesFirstTime: Date?
    private var lastBoundsSize: CGSize = .zero

    private var plotRect: CGRect = .zero
    private var yLow: Double = 0
    private var yHigh: Double = 1
    private var yTicks: [Double] = []
    private var hoverIndex: Int?
    private var trackingArea: NSTrackingArea?
    private var lastAxisKey: AxisKey?

    private struct AxisKey: Equatable {
        let yLow: Double
        let yHigh: Double
        let prevClose: Double?
        let range: ChartRange
        let style: Preferences.ChartStyle
        let count: Int
        let firstTime: Date?
        let lastTime: Date?
        let size: CGSize
        let isDark: Bool
    }

    // Hardware layers for draw-in stroke/area and zero-redraw scrubbing crosshair.
    private let areaLayer = CAGradientLayer()
    private let areaMaskLayer = CAShapeLayer()
    private let lineLayer = CAShapeLayer()
    private let crosshairLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()
    private let dotInnerLayer = CAShapeLayer()

    init(assetID: String, model: AppModel) {
        self.assetID = assetID
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        guard let root = layer else { return }

        areaLayer.mask = areaMaskLayer
        root.addSublayer(areaLayer)

        lineLayer.fillColor = nil
        lineLayer.lineWidth = 1.6
        lineLayer.lineCap = .round
        lineLayer.lineJoin = .round
        root.addSublayer(lineLayer)

        crosshairLayer.lineWidth = 1
        crosshairLayer.isHidden = true
        root.addSublayer(crosshairLayer)

        dotLayer.path = CGPath(ellipseIn: CGRect(x: -6, y: -6, width: 12, height: 12), transform: nil)
        dotLayer.fillColor = NSColor.white.cgColor
        dotLayer.shadowColor = NSColor.black.cgColor
        dotLayer.shadowOpacity = 0.25
        dotLayer.shadowRadius = 1.5
        dotLayer.shadowOffset = .zero
        dotLayer.isHidden = true

        dotInnerLayer.path = CGPath(ellipseIn: CGRect(x: -4, y: -4, width: 8, height: 8), transform: nil)
        dotLayer.addSublayer(dotInnerLayer)
        root.addSublayer(dotLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        guard interactive else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastBoundsSize else { return }
        lastBoundsSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rebuildGeometry(animate: false)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastAxisKey = nil
        needsDisplay = true
        LiveRefreshScheduler.shared.schedule(self)
    }

    func performCoalescedRefresh() {
        observeLiveQuote(animate: false, resetScrub: false)
    }

    func configure(
        assetID: String,
        baseCandles: [Candle],
        range: ChartRange,
        chartStyle: Preferences.ChartStyle,
        interactive: Bool,
        reduceMotion: Bool,
        debugScrub: Double?
    ) {
        let firstTimeChanged = baseCandles.first?.time != lastSeriesFirstTime || self.assetID != assetID
        let changed = self.assetID != assetID
            || baseCandles != self.baseCandles
            || range != self.range
            || chartStyle != self.chartStyle
            || interactive != self.interactive
            || reduceMotion != self.reduceMotion
            || debugScrub != self.debugScrub
        guard changed else { return }

        self.assetID = assetID
        self.baseCandles = baseCandles
        self.range = range
        self.chartStyle = chartStyle
        self.interactive = interactive
        self.reduceMotion = reduceMotion
        self.debugScrub = debugScrub
        self.displayCandles = (chartStyle == .candles && interactive) ? PriceChart.aggregate(baseCandles, to: 48) : baseCandles
        self.lastSeriesFirstTime = baseCandles.first?.time

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        observeLiveQuote(animate: firstTimeChanged && interactive && !reduceMotion, resetScrub: firstTimeChanged)
        CATransaction.commit()
    }

    private func observeLiveQuote(animate: Bool, resetScrub: Bool) {
        let live = withObservationTracking {
            let quote = model.market.quote(for: assetID)
            let redUp = model.preferences.redUp
            let extendedHours = model.preferences.showsExtendedHours
            return (quote, redUp, extendedHours)
        } onChange: { [weak self] in
            if let self { LiveRefreshScheduler.enqueue(self) }
        }

        let (quote, redUp, extendedHours) = live
        let display = quote?.display(extendedHours: extendedHours)
        trend = Trend(redUp: redUp)
        previousClose = range == .day ? display?.reference : nil

        // A chart without extended hours (Tencent's US minutes) would grow a spike to the pre-market price.
        let chartMissesPrice = display?.isExtended == true
            && (displayCandles.last?.time ?? .distantFuture) < (quote?.extended?.time ?? .distantPast).addingTimeInterval(-1800)
        if let price = display?.price, !displayCandles.isEmpty, !chartMissesPrice {
            let last = displayCandles.count - 1
            displayCandles[last].close = price
            if price > displayCandles[last].high { displayCandles[last].high = price }
            if price < displayCandles[last].low { displayCandles[last].low = price }
        }

        if let debugScrub, interactive, !displayCandles.isEmpty {
            let idx = min(max(Int(Double(displayCandles.count - 1) * debugScrub), 0), displayCandles.count - 1)
            hoverIndex = idx
            onScrub(displayCandles[idx])
        } else if resetScrub {
            hoverIndex = nil
            onScrub(nil)
        }

        rebuildGeometry(animate: animate)
    }

    private func computeDomainAndTicks() {
        guard !displayCandles.isEmpty else { return }
        var low = Double.infinity
        var high = -Double.infinity
        if chartStyle == .candles {
            for c in displayCandles {
                if c.low < low { low = c.low }
                if c.high > high { high = c.high }
            }
        } else {
            for c in displayCandles {
                if c.close < low { low = c.close }
                if c.close > high { high = c.close }
            }
        }
        if let prev = previousClose, prev > low - (high - low) * 0.5, prev < high + (high - low) * 0.5 {
            low = min(low, prev)
            high = max(high, prev)
        }
        let pad = max((high - low) * 0.12, abs(high) * 0.001, .leastNonzeroMagnitude)
        yLow = low - pad
        yHigh = high + pad
        yTicks = niceTicks(min: yLow, max: yHigh, targetCount: 4)
    }

    private func niceTicks(min lo: Double, max hi: Double, targetCount: Int) -> [Double] {
        let span = hi - lo
        guard span > 0, span.isFinite else { return [] }
        let roughStep = span / Double(max(1, targetCount - 1))
        let mag = pow(10.0, floor(log10(roughStep)))
        let norm = roughStep / mag
        let niceNorm: Double = norm < 1.5 ? 1 : (norm < 3 ? 2 : (norm < 7 ? 5 : 10))
        let step = niceNorm * mag
        let start = ceil(lo / step) * step
        var ticks: [Double] = []
        var v = start
        var guardCount = 0
        while v <= hi + step * 1e-9 && guardCount < 8 {
            ticks.append(v)
            v += step
            guardCount += 1
        }
        return ticks
    }

    private func resolvedTrendColor() -> ResolvedColor {
        let colors = ThemeColors.forAppearance(effectiveAppearance)
        guard let last = displayCandles.last, let first = displayCandles.first else { return colors.flat }
        return colors.trend(last.close - (previousClose ?? first.close), redUp: trend.redUp)
    }

    private func xCoord(_ index: Int) -> CGFloat {
        let count = displayCandles.count
        guard count > 1 else { return plotRect.midX }
        return plotRect.minX + plotRect.width * (CGFloat(index) + 0.5) / CGFloat(count)
    }

    private func yCoord(_ value: Double) -> CGFloat {
        let span = max(yHigh - yLow, .leastNonzeroMagnitude)
        return plotRect.minY + plotRect.height * (1 - CGFloat((value - yLow) / span))
    }

    private func rebuildGeometry(animate: Bool) {
        guard bounds.width > 20, bounds.height > 20, displayCandles.count >= 2 else {
            areaLayer.isHidden = true
            lineLayer.isHidden = true
            crosshairLayer.isHidden = true
            dotLayer.isHidden = true
            return
        }
        let prevYLow = yLow, prevYHigh = yHigh
        computeDomainAndTicks()

        // Only re-rasterize axes/gridlines (`needsDisplay = true`) when domain, ticks, style, or bounds changed!
        // On normal 1-second price ticks where Y-domain stays constant, `draw(_:)` does NOT run at all!
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let axisKey = AxisKey(
            yLow: (yLow * 1000).rounded(),
            yHigh: (yHigh * 1000).rounded(),
            prevClose: previousClose,
            range: range,
            style: chartStyle,
            count: displayCandles.count,
            firstTime: displayCandles.first?.time,
            lastTime: displayCandles.last?.time,
            size: bounds.size,
            isDark: isDark
        )
        if axisKey != lastAxisKey || chartStyle == .candles {
            lastAxisKey = axisKey
            let axisFont = FontCache.font(size: 10, weight: .regular, rounded: false, monospacedDigits: true)
            var maxLabelW: CGFloat = 28
            for tick in yTicks {
                let text = formatAxisNumber(tick)
                let attr = NSAttributedString(string: text, attributes: [.font: axisFont])
                let line = CTLineCreateWithAttributedString(attr)
                maxLabelW = max(maxLabelW, ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))))
            }
            let rightAxisW = maxLabelW + 8
            let bottomAxisH: CGFloat = 18
            let topPad: CGFloat = 4
            plotRect = CGRect(x: 0, y: topPad, width: max(10, bounds.width - rightAxisW), height: max(10, bounds.height - bottomAxisH - topPad))
            needsDisplay = true
        } else if prevYLow != yLow || prevYHigh != yHigh {
            // Keep plotRect intact; only update hardware line/area layers below.
        }

        let color = resolvedTrendColor()

        if chartStyle == .candles {
            areaLayer.isHidden = true
            lineLayer.isHidden = true
        } else {
            areaLayer.isHidden = false
            lineLayer.isHidden = false

            let path = CGMutablePath()
            var minY = plotRect.maxY
            for i in 0..<displayCandles.count {
                let p = CGPoint(x: xCoord(i), y: yCoord(displayCandles[i].close))
                if p.y < minY { minY = p.y }
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }

            lineLayer.frame = bounds
            lineLayer.path = path
            lineLayer.strokeColor = color.cgColor

            if let areaPath = path.mutableCopy() {
                areaPath.addLine(to: CGPoint(x: xCoord(displayCandles.count - 1), y: plotRect.maxY))
                areaPath.addLine(to: CGPoint(x: xCoord(0), y: plotRect.maxY))
                areaPath.closeSubpath()
                areaMaskLayer.frame = bounds
                areaMaskLayer.path = areaPath
            }
            areaLayer.frame = bounds
            areaLayer.colors = [color.nsColor.withAlphaComponent(0.22).cgColor, NSColor.clear.cgColor]
            areaLayer.startPoint = CGPoint(x: 0.5, y: max(0, minY / max(bounds.height, 1)))
            areaLayer.endPoint = CGPoint(x: 0.5, y: min(1, plotRect.maxY / max(bounds.height, 1)))

            if animate {
                lineLayer.removeAnimation(forKey: "drawIn")
                let strokeAnim = CABasicAnimation(keyPath: "strokeEnd")
                strokeAnim.fromValue = 0
                strokeAnim.toValue = 1
                strokeAnim.duration = 0.3 * Motion.slowdown
                strokeAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
                lineLayer.add(strokeAnim, forKey: "drawIn")

                areaLayer.removeAnimation(forKey: "fadeIn")
                let fadeAnim = CABasicAnimation(keyPath: "opacity")
                fadeAnim.fromValue = 0
                fadeAnim.toValue = 1
                fadeAnim.duration = 0.3 * Motion.slowdown
                fadeAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
                areaLayer.add(fadeAnim, forKey: "fadeIn")
            }
        }

        updateCrosshairLayer(color: color)
    }

    private func updateCrosshairLayer(color: ResolvedColor) {
        guard let idx = hoverIndex, displayCandles.indices.contains(idx) else {
            crosshairLayer.isHidden = true
            dotLayer.isHidden = true
            return
        }
        let x = xCoord(idx)
        let y = yCoord(displayCandles[idx].close)
        let colors = ThemeColors.forAppearance(effectiveAppearance)
        let line = CGMutablePath()
        line.move(to: CGPoint(x: x, y: plotRect.minY))
        line.addLine(to: CGPoint(x: x, y: plotRect.maxY))
        crosshairLayer.frame = bounds
        crosshairLayer.path = line
        crosshairLayer.strokeColor = colors.refLine
        crosshairLayer.isHidden = false

        dotInnerLayer.fillColor = color.cgColor
        dotLayer.position = CGPoint(x: x, y: y)
        dotLayer.isHidden = false
    }

    // MARK: Scrubbing (Zero SwiftUI chart redraws!)

    override func mouseMoved(with event: NSEvent) {
        guard interactive, !displayCandles.isEmpty, plotRect.width > 0 else { return }
        let loc = convert(event.locationInWindow, from: nil)
        guard plotRect.contains(loc) else {
            clearHover()
            return
        }
        let frac = (loc.x - plotRect.minX) / plotRect.width
        let idx = min(max(Int((frac * CGFloat(displayCandles.count) - 0.5).rounded()), 0), displayCandles.count - 1)
        if idx != hoverIndex {
            hoverIndex = idx
            let color = resolvedTrendColor()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateCrosshairLayer(color: color)
            CATransaction.commit()
            onScrub(displayCandles[idx])
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard interactive, debugScrub == nil else { return }
        clearHover()
    }

    private func clearHover() {
        guard hoverIndex != nil else { return }
        hoverIndex = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        crosshairLayer.isHidden = true
        dotLayer.isHidden = true
        CATransaction.commit()
        onScrub(nil)
    }

    // MARK: Axes, Gridlines, Previous Close & Candlesticks

    override func draw(_ dirtyRect: NSRect) {
        guard displayCandles.count >= 2, plotRect.width > 0,
              let ctx = NSGraphicsContext.current?.cgContext else { return }

        var primary = NSColor.labelColor
        var secondary = NSColor.secondaryLabelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            primary = NSColor.labelColor.usingColorSpace(.sRGB) ?? .labelColor
            secondary = NSColor.secondaryLabelColor.usingColorSpace(.sRGB) ?? .secondaryLabelColor
        }

        let yFont = FontCache.font(size: 10, weight: .regular, rounded: false, monospacedDigits: true)
        let xFont = FontCache.font(size: 10, weight: .regular, rounded: false, monospacedDigits: false)

        // Y-axis gridlines and trailing labels.
        ctx.saveGState()
        ctx.setStrokeColor(primary.withAlphaComponent(0.08).cgColor)
        ctx.setLineWidth(0.5)
        for tick in yTicks {
            let y = yCoord(tick).rounded() + 0.25
            ctx.move(to: CGPoint(x: plotRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            ctx.strokePath()

            let label = formatAxisNumber(tick)
            drawAxisText(label, x: plotRect.maxX + 6, y: y, centered: false, font: yFont, color: secondary, in: ctx)
        }
        ctx.restoreGState()

        // Previous close dashed rule on 1日.
        if let prev = previousClose, prev >= yLow, prev <= yHigh {
            let y = yCoord(prev)
            ctx.saveGState()
            ctx.setStrokeColor(secondary.withAlphaComponent(0.7).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [2, 3])
            ctx.move(to: CGPoint(x: plotRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            ctx.strokePath()
            ctx.restoreGState()
        }

        // X-axis date/time labels (4 evenly inset points).
        let indices = xLabelIndices(displayCandles.count)
        let xFormat = xAxisFormat()
        let xLabelY = plotRect.maxY + 10
        for idx in indices where displayCandles.indices.contains(idx) {
            let text = displayCandles[idx].time.formatted(xFormat)
            drawAxisText(text, x: xCoord(idx), y: xLabelY, centered: true, font: xFont, color: secondary, in: ctx)
        }

        // Candlesticks (drawn directly in one pass — zero SwiftUI `ForEach` / `Path` views!).
        if chartStyle == .candles {
            let bodyW = max(2, plotRect.width / CGFloat(displayCandles.count) * 0.6)
            var upColor = trend.nsColor(1)
            var downColor = trend.nsColor(-1)
            var flatColor = Palette.nsFlat
            effectiveAppearance.performAsCurrentDrawingAppearance {
                upColor = upColor.usingColorSpace(.sRGB) ?? upColor
                downColor = downColor.usingColorSpace(.sRGB) ?? downColor
                flatColor = flatColor.usingColorSpace(.sRGB) ?? flatColor
            }
            ctx.saveGState()
            ctx.setLineWidth(1)
            for i in 0..<displayCandles.count {
                let c = displayCandles[i]
                let diff = c.close - c.open
                let col: CGColor = diff > 0 ? upColor.cgColor : (diff < 0 ? downColor.cgColor : flatColor.cgColor)
                let x = xCoord(i)
                let yH = yCoord(c.high)
                let yL = yCoord(c.low)
                let yO = yCoord(c.open)
                let yC = yCoord(c.close)

                ctx.setStrokeColor(col)
                ctx.move(to: CGPoint(x: x, y: yH))
                ctx.addLine(to: CGPoint(x: x, y: yL))
                ctx.strokePath()

                let bodyRect = CGRect(x: x - bodyW / 2, y: min(yO, yC), width: bodyW, height: max(1, abs(yO - yC)))
                ctx.setFillColor(col)
                ctx.addPath(CGPath(roundedRect: bodyRect, cornerWidth: 1, cornerHeight: 1, transform: nil))
                ctx.fillPath()
            }
            ctx.restoreGState()
        }
    }

    private func drawAxisText(_ text: String, x: CGFloat, y: CGFloat, centered: Bool, font: NSFont, color: NSColor, in ctx: CGContext) {
        let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let line = CTLineCreateWithAttributedString(attr)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let drawX = centered ? max(0, min(plotRect.maxX - width, x - width / 2)) : x
        ctx.textPosition = CGPoint(x: drawX, y: y + (ascent - descent) / 2)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private func xLabelIndices(_ count: Int) -> [Int] {
        guard count > 4 else { return Array(0..<count) }
        return (0..<4).map { Int((Double(count - 1) * (0.1 + Double($0) * 0.8 / 3)).rounded()) }
    }

    private func xAxisFormat() -> Date.FormatStyle {
        switch range {
        case .hour, .fourHours, .day: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        case .week, .month, .quarter: .dateTime.month(.defaultDigits).day()
        case .year, .all: .dateTime.year().month(.defaultDigits)
        }
    }

    private func formatAxisNumber(_ value: Double) -> String {
        let mag = abs(value)
        if mag >= 1000 { return PriceText.fixed(value, fractionDigits: 0) }
        if mag >= 100 { return PriceText.fixed(value, fractionDigits: 1) }
        if mag >= 1 { return PriceText.fixed(value, fractionDigits: 2) }
        return value.formatted(.number.precision(.significantDigits(1...4)))
    }
}

private struct ChartSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(.primary.opacity(0.05))
            .overlay {
                // A resting baseline where the line will draw.
                Capsule().fill(.primary.opacity(0.08)).frame(height: 2).padding(.horizontal, 16)
            }
            .opacity(dim ? 0.55 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
            .accessibilityLabel(L10n.text("正在载入图表"))
    }
}

private struct ChartMessage: View {
    let text: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Button(L10n.text("重试"), action: retry)
                .buttonStyle(PressScale())
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .capsuleLayer(radius: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.primary.opacity(0.04), in: .rect(cornerRadius: 10, style: .continuous))
    }
}
