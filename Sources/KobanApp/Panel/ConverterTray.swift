import AppKit
import KobanCore
import Observation
import SwiftUI

/// Side-by-side currency cells. The source wears a hairline of gold that slides between cells; the others roll their digits.
struct ConverterTray: View {
    @Environment(AppModel.self) private var model
    @Namespace private var kintsugi

    var body: some View {
        let codes = model.converterCodes
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                ForEach(codes, id: \.self) { code in
                    ConverterCell(code: code, codes: codes, namespace: kintsugi)
                }
            }
            .padding(6)
            .frame(height: 74)
            .depthCard(radius: 18)
            .animation(Motion.spring, value: codes)

            RateLine(codes: codes)
                .padding(.horizontal, 8)
                .frame(height: 22)
        }
    }
}

private struct ConverterCell: View {
    let code: String
    let codes: [String]
    let namespace: Namespace.ID
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        // Notice: `ConverterCell` does NOT observe any `QuoteSlot` or `amountText` in SwiftUI `body`!
        // `LiveConverterAmount` observes the 1–2 relevant `QuoteSlot`s natively, so FX ticks cause
        // ZERO SwiftUI layout/diffing or `ViewThatFits` recalculation!
        let currency = Currency.named(code) ?? Currency.fiat[0]
        let isSource = code == model.source
        let hovered = hovering || model.debug.hoverCell == code
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                CurrencyLogo(currency: currency, size: 16)
                Text(verbatim: code)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer(minLength: 0)
            }
            LiveConverterAmount(code: code, model: model)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            EquatableView(content: CurrencyMenu(code: code, codes: codes, model: model))
                .opacity(hovered ? 1 : 0)
                .padding(.top, 6)
                .padding(.trailing, 5)
        }
        .capsuleLayer(radius: 12, highlighted: hovered && !isSource)
        .overlay {
            if isSource {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [Palette.champagne, Palette.gold], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                    .matchedGeometryEffect(id: "kintsugi", in: namespace)
            }
        }
        .contentShape(.rect)
        .onTapGesture { model.beginEditing(code) }
        .onHover { hovering in withAnimation(Motion.hover) { self.hovering = hovering; model.hoveredCell = hovering ? code : nil } }
        .accessibilityElement(children: .combine)
        .modifier(LiveAccessibility(label: currency.name(locale: L10n.locale())) { model.converterText(code) })
        .accessibilityHint(L10n.text("点按以输入金额"))
        .accessibilityAddTraits(.isButton)
    }
}

/// Self-observing native converter amount + hardware-blinking caret (zero SwiftUI updates on FX ticks,
/// zero 530 ms Task.sleep loop for the caret).
private struct LiveConverterAmount: NSViewRepresentable {
    let code: String
    let model: AppModel

    func makeNSView(context: Context) -> LiveConverterAmountNSView {
        LiveConverterAmountNSView(
            code: code,
            model: model,
            scale: context.environment.displayScale,
            reduceMotion: context.environment.accessibilityReduceMotion
        )
    }

    func updateNSView(_ view: LiveConverterAmountNSView, context: Context) {
        view.configure(code: code, scale: context.environment.displayScale, reduceMotion: context.environment.accessibilityReduceMotion)
    }
}

@MainActor
private final class LiveConverterAmountNSView: NSView, LiveRefreshable {
    private var code: String
    private let model: AppModel
    private var displayScale: CGFloat
    private var reduceMotion: Bool
    private let labelLayer = RollingTextLayer()
    private let caretLayer = CALayer()
    private var caretVisible = false
    private var lastBoundsSize: CGSize = .zero
    private var pendingInitial = true

    init(code: String, model: AppModel, scale: CGFloat, reduceMotion: Bool) {
        self.code = code
        self.model = model
        self.displayScale = max(1, scale)
        self.reduceMotion = reduceMotion
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(labelLayer)
        caretLayer.cornerRadius = 0.75
        caretLayer.isHidden = true
        layer?.addSublayer(caretLayer)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        observeAndUpdate(initial: true)
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(code: String, scale: CGFloat, reduceMotion: Bool) {
        let changed = self.code != code || self.displayScale != max(1, scale) || self.reduceMotion != reduceMotion
        guard changed else { return }
        if self.code != code { pendingInitial = true }
        self.code = code
        self.displayScale = max(1, scale)
        self.reduceMotion = reduceMotion
        LiveRefreshScheduler.shared.schedule(self)
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastBoundsSize else { return }
        lastBoundsSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        positionChildren()
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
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
            let isSource = code == model.source
            let editing = isSource && model.isEditingAmount
            let value = model.converterValue(code)
            let text = model.converterText(code) ?? "—"
            return (editing, value, text)
        } onChange: { [weak self] in
            if let self { LiveRefreshScheduler.enqueue(self) }
        }
        let (editing, value, text) = state
        let colors = ThemeColors.forAppearance(effectiveAppearance)
        let fullW = GlyphAtlas.shared.measureWidth(text, size: 17, weight: .medium, rounded: true, monospacedDigits: true)
        let availW = bounds.width > 0 ? max(10, bounds.width - (editing ? 3 : 0)) : fullW
        let shrink = fullW > availW + 0.5
        let effectiveFontSize: CGFloat = shrink ? max(17 * 0.6, (17 * availW / fullW).rounded(.down)) : 17

        labelLayer.update(
            text: text,
            value: value ?? 0,
            dimmedFrom: Int.max,
            animates: !initial && !editing && !shrink,
            reduceMotion: reduceMotion,
            fontSize: effectiveFontSize,
            fontWeight: .medium,
            rounded: true,
            color: value == nil ? colors.tertiary : colors.label,
            scale: displayScale
        )
        setCaretVisible(editing, goldCG: colors.gold.cgColor)
        positionChildren()
    }

    private func setCaretVisible(_ visible: Bool, goldCG: CGColor) {
        caretLayer.backgroundColor = goldCG
        guard visible != caretVisible else { return }
        caretVisible = visible
        caretLayer.isHidden = !visible
        caretLayer.removeAnimation(forKey: "blink")
        if visible {
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.values = [1, 1, 0, 0]
            blink.keyTimes = [0, 0.5, 0.5, 1]
            blink.calculationMode = .discrete
            blink.duration = 1.06
            blink.repeatCount = .infinity
            caretLayer.add(blink, forKey: "blink")
        }
    }

    private func positionChildren() {
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return }
        let caretSpace: CGFloat = caretVisible ? 2.5 : 0
        let lw = min(labelLayer.contentWidth, max(0, w - caretSpace))
        let lh = labelLayer.contentHeight
        let lx = max(0, w - caretSpace - lw)
        let ly = ((h - lh) / 2).rounded()
        labelLayer.frame = CGRect(x: lx, y: ly, width: lw, height: lh)
        if caretVisible {
            caretLayer.frame = CGRect(x: w - 1.5, y: ((h - 17) / 2).rounded(), width: 1.5, height: 17)
        }
    }
}

/// A tiny chevron that opens the currency menu: fiat and crypto, already-used ones disabled, and 移除.
/// `Equatable` on `(code, codes)` prevents SwiftUI from diffing 81 menu buttons on every price tick!
private struct CurrencyMenu: View, Equatable {
    let code: String
    let codes: [String]
    let model: AppModel

    static func == (lhs: CurrencyMenu, rhs: CurrencyMenu) -> Bool {
        lhs.code == rhs.code && lhs.codes == rhs.codes
    }

    var body: some View {
        Menu {
            CurrencyChoices(current: code, used: Set(codes)) { model.replaceCurrency(code, with: $0) }
            Divider()
            Button(L10n.text("移除"), role: .destructive) { model.removeCurrency(code) }
                .disabled(codes.count <= 1)
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.format("更换货币，当前为 %@", code))
    }
}

private struct AddCurrencyMenu: View, Equatable {
    let codes: [String]
    let model: AppModel

    static func == (lhs: AddCurrencyMenu, rhs: AddCurrencyMenu) -> Bool {
        lhs.codes == rhs.codes
    }

    var body: some View {
        Menu {
            CurrencyChoices(current: nil, used: Set(codes)) { model.addCurrency($0) }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .bold))
                .frame(width: 20, height: 20)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.text("添加货币"))
        .accessibilityLabel(L10n.text("添加货币"))
    }
}

struct CurrencyChoices: View {
    let current: String?
    let used: Set<String>
    let onPick: (String) -> Void

    var body: some View {
        let locale = L10n.locale()
        Section(L10n.text("法定货币")) { items(Currency.fiat, locale: locale) }
        Section(L10n.text("加密货币")) { items(Currency.crypto, locale: locale) }
    }

    private func items(_ currencies: [Currency], locale: Locale) -> some View {
        ForEach(currencies) { currency in
            Button {
                onPick(currency.code)
            } label: {
                if currency.code == current {
                    Label("\(currency.code)  \(currency.name(locale: locale))", systemImage: "checkmark")
                } else {
                    Text(verbatim: "\(currency.code)  \(currency.name(locale: locale))")
                }
            }
            .disabled(used.contains(currency.code) && currency.code != current)
        }
    }
}

/// `1 USD = 160.68 JPY` for the source and the cell under the pointer (else the next cell), and a quiet ＋.
private struct RateLine: View {
    let codes: [String]
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            LiveRateText(codes: codes, model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if codes.count < Preferences.converterLimit {
                EquatableView(content: AddCurrencyMenu(codes: codes, model: model))
            }
        }
    }
}

private struct LiveRateText: NSViewRepresentable {
    let codes: [String]
    let model: AppModel

    func makeNSView(context: Context) -> LiveRateTextNSView {
        LiveRateTextNSView(
            codes: codes,
            model: model,
            scale: context.environment.displayScale,
            reduceMotion: context.environment.accessibilityReduceMotion
        )
    }

    func updateNSView(_ view: LiveRateTextNSView, context: Context) {
        view.configure(codes: codes, scale: context.environment.displayScale, reduceMotion: context.environment.accessibilityReduceMotion)
    }
}

@MainActor
private final class LiveRateTextNSView: NSView, LiveRefreshable {
    private var codes: [String]
    private let model: AppModel
    private var displayScale: CGFloat
    private var reduceMotion: Bool
    private let labelLayer = RollingTextLayer()
    private var lastBoundsSize: CGSize = .zero
    private var pendingInitial = true

    init(codes: [String], model: AppModel, scale: CGFloat, reduceMotion: Bool) {
        self.codes = codes
        self.model = model
        self.displayScale = max(1, scale)
        self.reduceMotion = reduceMotion
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(labelLayer)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        observeAndUpdate(initial: true)
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(codes: [String], scale: CGFloat, reduceMotion: Bool) {
        let changed = self.codes != codes || self.displayScale != max(1, scale) || self.reduceMotion != reduceMotion
        guard changed else { return }
        self.codes = codes
        self.displayScale = max(1, scale)
        self.reduceMotion = reduceMotion
        LiveRefreshScheduler.shared.schedule(self)
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastBoundsSize else { return }
        lastBoundsSize = bounds.size
        let lh = labelLayer.contentHeight
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        labelLayer.frame = CGRect(x: 0, y: ((bounds.height - lh) / 2).rounded(), width: labelLayer.contentWidth, height: lh)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        pendingInitial = true
        LiveRefreshScheduler.shared.schedule(self)
    }

    func performCoalescedRefresh() {
        let isInitial = pendingInitial
        pendingInitial = false
        observeAndUpdate(initial: isInitial)
    }

    private func observeAndUpdate(initial: Bool) {
        let result: (String, Double)? = withObservationTracking {
            let source = model.source
            let target = (model.hoveredCell ?? model.debug.hoverCell).flatMap { $0 == source ? nil : $0 } ?? codes.first { $0 != source }
            guard let target, let rate = model.converterRate(from: source, to: target) else { return nil }
            return ("1 \(source) = \(Format.rate(rate)) \(target)", rate)
        } onChange: { [weak self] in
            if let self { LiveRefreshScheduler.enqueue(self) }
        }
        if let (text, rate) = result {
            let colors = ThemeColors.forAppearance(effectiveAppearance)
            labelLayer.isHidden = false
            labelLayer.update(
                text: text,
                value: rate,
                dimmedFrom: Int.max,
                animates: !initial,
                reduceMotion: reduceMotion,
                fontSize: 11,
                fontWeight: .medium,
                rounded: false,
                color: colors.secondary,
                scale: displayScale
            )
            let lh = labelLayer.contentHeight
            labelLayer.frame = CGRect(x: 0, y: ((bounds.height - lh) / 2).rounded(), width: labelLayer.contentWidth, height: lh)
        } else {
            labelLayer.isHidden = true
        }
    }
}

extension View {
    /// Layer two: a tray or card one step in from the shell, lit along its top edge.
    func depthCard(radius: CGFloat) -> some View {
        modifier(DepthLayer(radius: radius, level: 2, highlighted: false))
    }

    /// Layer three: an interactive capsule on a card.
    func capsuleLayer(radius: CGFloat, highlighted: Bool = false) -> some View {
        modifier(DepthLayer(radius: radius, level: 3, highlighted: highlighted))
    }
}

private struct DepthLayer: ViewModifier {
    let radius: CGFloat
    let level: Int
    let highlighted: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill: Double = level == 2 ? (dark ? 0.05 : 0.045) : (dark ? (highlighted ? 0.1 : 0.065) : (highlighted ? 0.95 : 0.78))
        content
            .background {
                shape
                    .fill(level == 3 && !dark ? Color.white.opacity(fill) : (dark ? Color.white.opacity(fill) : Color.black.opacity(fill)))
                    .shadow(color: .black.opacity(level == 3 ? (dark ? 0.25 : 0.06) : 0), radius: 2, y: 1)
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.12 : 0.7), .clear], startPoint: .top, endPoint: .center), lineWidth: 0.5)
            }
    }
}
