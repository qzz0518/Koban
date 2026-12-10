import KobanCore
import SwiftUI

/// What the status item shows. Also rendered in the 状态栏 settings preview, so it is coloured only
/// through the environment: it follows whatever appearance it is drawn in.
struct MenuBarView: View {
    /// Reports the content width and whether a change should animate (carousel steps do).
    var onWidth: ((CGFloat, Bool) -> Void)?
    /// The settings preview hugs the trailing edge, as status items do.
    var alignment: Alignment = .center
    /// Overrides the layout and colouring, for previews.
    var layout: Preferences.MenuBarLayout?
    var coloring: Preferences.MenuBarColoring?

    @Environment(AppModel.self) private var model
    @Environment(HoverState.self) private var hover: HoverState?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var carouselIndex = 0

    var body: some View {
        let preferences = model.preferences
        let assets = preferences.menuBar.compactMap { id in preferences.watchlist.first { $0.id == id } }
        // A preview passes its own layout and never steps down.
        let iconOnly = layout == nil && model.menuBarCompaction == 2
        let layout = layout ?? (model.menuBarCompaction == 1 ? .carousel : preferences.layout)
        let carousel = !iconOnly && layout == .carousel && assets.count > 1
        let current = carousel ? assets[carouselIndex % assets.count] : nil
        let paused = preferences.carouselPausesOnHover && (hover?.isHovering ?? false)

        ZStack {
            if assets.isEmpty || iconOnly {
                MascotGlyph()
                    .frame(width: 17, height: 17)
                    .reportWidth(onWidth, animated: false)
            } else if let current {
                TickerView(asset: current, twoLine: false, coloring: coloring)
                    .reportWidth(onWidth, animated: true)
                    .id(current.id)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: .top).combined(with: .opacity)))
            } else {
                HStack(spacing: layout == .twoLine ? 9 : 10) {
                    ForEach(assets) { TickerView(asset: $0, twoLine: layout == .twoLine, coloring: coloring) }
                }
                .reportWidth(onWidth, animated: false)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .clipped()
        .opacity(model.connection == .offline ? 0.5 : 1)
        .environment(\.trend, model.trend)
        .environment(\.smartPrices, model.smartPrices)
        .task(id: carousel && !paused ? preferences.carouselSeconds : 0) {
            guard carousel, !paused else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(preferences.carouselSeconds))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.2)) { carouselIndex += 1 }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    func reportWidth(_ onWidth: ((CGFloat, Bool) -> Void)?, animated: Bool) -> some View {
        fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.up) } action: { onWidth?($0, animated) }
    }
}

private struct TickerView: View {
    let asset: Asset
    let twoLine: Bool
    var coloring: Preferences.MenuBarColoring?
    @Environment(AppModel.self) private var model
    @Environment(\.trend) private var trend
    @Environment(\.smartPrices) private var smart
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 单色: the change flashes its trend colour for a moment when it ticks.
    @State private var flash: Color?

    var body: some View {
        let preferences = model.preferences
        let quote = model.market.quote(for: asset.id)
        let display = quote?.display(extendedHours: preferences.showsExtendedHours)
        let mono = (coloring ?? preferences.menuBarColoring) == .mono
        let changeColor: AnyShapeStyle = mono ? AnyShapeStyle(flash ?? .primary) : AnyShapeStyle(trend.color(display?.change ?? 0))
        Group {
            if twoLine {
                HStack(spacing: 4) {
                    if preferences.showsLogo { AssetLogo(asset: asset, size: 14) }
                    VStack(alignment: .leading, spacing: -1) {
                        price(quote, display: display, size: 9.5, weight: .semibold)
                        HStack(spacing: 3) {
                            Text(asset.label)
                                .foregroundStyle(.secondary)
                            if preferences.showsChange, let quote, let display {
                                change(quote, display: display).foregroundStyle(changeColor)
                            }
                        }
                        .font(.system(size: 7.5, weight: .semibold))
                    }
                }
                .padding(.top, 1)
            } else {
                HStack(spacing: 4) {
                    if preferences.showsLogo { AssetLogo(asset: asset, size: 14) }
                    // Label, price and change differ in size: they share a baseline, not a centre.
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if preferences.showsLabel {
                            Text(asset.label)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        price(quote, display: display, size: 12, weight: .medium)
                        if preferences.showsChange, let quote, let display {
                            change(quote, display: display)
                                .font(.price(11))
                                .foregroundStyle(changeColor)
                        }
                    }
                }
            }
        }
        .lineLimit(1)
        // Hard cuts, not fades: every animated frame in a status item is re-snapshotted for each
        // menu bar (one per display), which kept rolling digits near 95 % CPU on macOS 27.
        .onChange(of: display?.price) { old, new in
            guard mono, let old, let new, old != new, !reduceMotion else { return }
            flash = trend.color(new - old)
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                flash = nil
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(quote, display: display))
    }

    @ViewBuilder private func price(_ quote: Quote?, display: Quote.Display?, size: CGFloat, weight: Font.Weight) -> some View {
        if let quote, let display {
            Text(PriceText.string(display.price, scale: quote.priceScale, compact: true, smart: smart))
                .font(.price(size, weight))
        } else {
            Text(verbatim: "—").font(.price(size, weight)).foregroundStyle(.secondary)
        }
    }

    private func change(_ quote: Quote, display: Quote.Display) -> some View {
        let text = model.preferences.changeDisplay == .percent
            ? PriceText.percent(display.changePercent)
            : Format.change(display.change, scale: quote.priceScale, smart: smart)
        return Text(text)
    }

    private func accessibilityText(_ quote: Quote?, display: Quote.Display?) -> String {
        guard let quote, let display else { return asset.label }
        var parts = [asset.label]
        if display.isExtended, let label = display.session.label {
            parts.append(label)
        }
        parts.append(PriceText.string(display.price, scale: quote.priceScale, smart: smart))
        parts.append(PriceText.percent(display.changePercent))
        return parts.joined(separator: ", ")
    }
}
