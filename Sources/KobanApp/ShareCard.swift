import AppKit
import KobanCore
import SwiftUI

/// 拷贝行情卡片: a designed card that pastes well into a chat. Not glass: it has to survive as a PNG.
struct ShareCard: View {
    let asset: Asset
    let quote: Quote?
    let range: ChartRange
    let candles: [Candle]
    let trend: Trend
    let smart: Bool
    let extendedHours: Bool
    let logo: NSImage?

    var body: some View {
        let scale = quote?.priceScale ?? 100
        let display = quote?.display(extendedHours: extendedHours)
        // Longer ranges show the move over the range, as the spotlight hero does.
        let change = range == .day ? display?.change : display.flatMap { d in candles.first.map { d.price - $0.close } }
        let percent = range == .day ? display?.changePercent : change.flatMap { change in candles.first.map { $0.close == 0 ? 0 : change / $0.close * 100 } }
        let up = (change ?? 0) >= 0
        let accent = trend.color(change ?? 0)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Group {
                    if let logo {
                        Image(nsImage: logo).resizable().interpolation(.high)
                    } else {
                        Circle().fill(.white.opacity(0.15)).overlay { Text(asset.label.prefix(1)).font(.system(size: 16, weight: .bold)) }
                    }
                }
                .frame(width: 34, height: 34)
                .clipShape(.circle)
                .overlay { Circle().strokeBorder(.white.opacity(0.12), lineWidth: 0.75) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(asset.label).font(.system(size: 17, weight: .semibold))
                    Text(asset.displayName).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                if range == .day, let display, display.isExtended, let label = display.session.label {
                    Text(label)
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.1), in: .capsule)
                }
                Text(range.title)
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.1), in: .capsule)
            }
            if let quote, let display {
                Text(verbatim: PriceText.string(display.price, scale: scale, smart: smart))
                    .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                    .padding(.top, 18)
                HStack(spacing: 8) {
                    Image(systemName: up ? "arrow.up.right" : "arrow.down.right")
                    Text(verbatim: "\(Format.change(change ?? display.change, scale: scale, smart: smart))  \(PriceText.percent(percent ?? display.changePercent))")
                }
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(accent)
                if range == .day, display.isExtended {
                    Text(verbatim: "\(L10n.format("收盘 %@", PriceText.string(quote.price, scale: scale, smart: smart)))  \(Format.change(quote.change, scale: scale, smart: smart))  \(PriceText.percent(quote.changePercent))")
                        .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.top, 4)
                }
            }
            ShareChart(candles: candles, color: accent)
                .frame(height: 110)
                .padding(.top, 16)
            HStack(alignment: .bottom) {
                Text(Date.now.formatted(.dateTime.year().month().day().hour().minute()))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45))
                Spacer()
                HStack(spacing: 6) {
                    MascotView(mood: up ? .happy : .neutral, blinks: false)
                        .frame(width: 26, height: 26)
                    Text(verbatim: "Koban")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(.top, 14)
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(width: 420)
        .background {
            ZStack {
                LinearGradient(colors: [Color(nsColor: NSColor(hex: 0x1E1C1A)), Color(nsColor: NSColor(hex: 0x121110))], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [accent.opacity(0.22), .clear], center: UnitPoint(x: 0.85, y: 0), startRadius: 0, endRadius: 320)
                RadialGradient(colors: [Palette.brandTop.opacity(0.14), .clear], center: UnitPoint(x: 0, y: 1), startRadius: 0, endRadius: 260)
            }
        }
        .clipShape(.rect(cornerRadius: 24, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    /// Renders at 2x and puts the PNG on the pasteboard, or writes it to `-KobanShareCard <path>`.
    @MainActor static func copy(asset: Asset, range: ChartRange, model: AppModel) {
        guard let png = render(asset: asset, range: range, model: model) else { return }
        if let path = model.debug.shareCardPath {
            try? png.write(to: URL(fileURLWithPath: path))
            print("KOBAN_SHARE \(path)")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
        model.showToast(L10n.text("已拷贝行情卡片"))
    }

    @MainActor static func render(asset: Asset, range: ChartRange, model: AppModel) -> Data? {
        var candles: [Candle] = []
        if case .loaded(let loaded)? = model.chart(asset.id, range) { candles = loaded }
        let logo = asset.logos.first.flatMap { LogoStore.shared.nsImage(for: $0) }
        let card = ShareCard(asset: asset, quote: model.market.quotes[asset.id], range: range, candles: candles, trend: model.trend, smart: model.smartPrices, extendedHours: model.preferences.showsExtendedHours, logo: logo)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

private struct ShareChart: View {
    let candles: [Candle]
    let color: Color

    var body: some View {
        Canvas { context, size in
            let closes = candles.map(\.close)
            guard closes.count > 1, let low = closes.min(), let high = closes.max() else { return }
            let span = max(high - low, abs(high) * 0.0005)
            let points = closes.enumerated().map { CGPoint(x: size.width * CGFloat($0.offset) / CGFloat(closes.count - 1), y: 4 + (size.height - 8) * (1 - CGFloat(($0.element - low) / span))) }
            var line = Path()
            line.addLines(points)
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.3), color.opacity(0)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            let end = points.last!
            context.fill(Path(ellipseIn: CGRect(x: end.x - 3.5, y: end.y - 3.5, width: 7, height: 7)), with: .color(color))
        }
    }
}
