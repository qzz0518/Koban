import KobanCore
import SwiftUI

/// While searching: results for the query, or — with an empty field and a signed-in account — the TradingView suggestions.
struct SearchBody: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let query = model.searchText.trimmingCharacters(in: .whitespaces)
        Group {
            if query.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    TradingViewSuggestions()
                    if model.account.state != .signedIn || suggestionsEmpty {
                        SearchMessage(symbol: "magnifyingglass", title: L10n.text("搜索股票、汇率、加密货币…"), detail: L10n.text("试试代码（如 AAPL、USDJPY）或名称（如 茅台、toyota）。"))
                    }
                }
            } else {
                SearchResultList(query: query)
            }
        }
        .padding(.horizontal, 8)
    }

    private var suggestionsEmpty: Bool {
        !model.account.watchlists.contains { ($0.symbols ?? []).contains { !model.contains($0) } }
    }
}

private struct SearchResultList: View {
    let query: String
    @Environment(AppModel.self) private var model
    @State private var showsDerivatives = false

    var body: some View {
        Group {
            switch model.search {
            case .loading:
                SearchMessage(symbol: nil, title: L10n.text("正在搜索…"), detail: nil) { ProgressView().controlSize(.small) }
            case .failed(let message):
                SearchMessage(symbol: "wifi.exclamationmark", title: L10n.text("搜索失败"), detail: message) {
                    Button(L10n.text("重试")) { Task { await model.runSearch(query) } }
                        .buttonStyle(PressScale())
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .capsuleLayer(radius: 12)
                }
            case .results(let results) where results.isEmpty:
                SearchMessage(symbol: "magnifyingglass", title: L10n.format("没有找到“%@”", query), detail: L10n.text("试试代码（如 AAPL、USDJPY）或英文名称。"))
            case .results(let results):
                list(results)
            }
        }
        .task(id: query) {
            model.searchKind = nil
            showsDerivatives = false
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await model.runSearch(query)
        }
    }
}

extension SearchResultList {
    /// The main hits, a 全部 / 股票 / 基金… filter when they span several kinds, and warrants, CBBCs,
    /// bonds and the like folded into one row until asked for.
    @ViewBuilder private func list(_ results: SearchResults) -> some View {
        @Bindable var model = model
        let kinds = Asset.Kind.allCases.filter { kind in results.assets.contains { $0.kind == kind } }
        VStack(spacing: 2) {
            if kinds.count > 1 {
                SegmentCapsule(values: [nil] + kinds.map(Optional.some), title: { $0?.title ?? L10n.text("全部") }, selection: $model.searchKind)
                    .accessibilityLabel(L10n.text("资产类别"))
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
            }
            ForEach(results.assets.filter { model.searchKind == nil || $0.kind == model.searchKind }) { AssetResultRow(asset: $0) }
            if model.searchKind == nil, !results.derivatives.isEmpty {
                if showsDerivatives || results.assets.isEmpty {
                    ForEach(results.derivatives) { AssetResultRow(asset: $0) }
                } else {
                    Button {
                        withAnimation(Motion.spring) { showsDerivatives = true }
                    } label: {
                        HStack {
                            Text(L10n.format("另有 %d 个权证、牛熊证、债券等", results.derivatives.count))
                            Spacer()
                            Image(systemName: "chevron.down")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct SearchMessage<Accessory: View>: View {
    let symbol: String?
    let title: String
    let detail: String?
    @ViewBuilder var accessory: Accessory

    init(symbol: String?, title: String, detail: String?, @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.accessory = accessory()
    }

    var body: some View {
        VStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.tertiary)
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            accessory
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 28)
    }
}

/// A search result or a TradingView list entry: logo, label, exchange, name, kind, add button.
struct AssetResultRow: View {
    let asset: Asset
    var compact = false
    /// Overrides the default add/remove toggle.
    var onAdd: (() -> Void)?
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let added = model.contains(asset.id)
        HStack(spacing: 10) {
            AssetLogo(asset: asset, size: compact ? 22 : 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(asset.label)
                        .font(.system(size: 13, weight: .semibold))
                    if !asset.exchange.isEmpty {
                        Text(asset.exchange)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.primary.opacity(0.07), in: .capsule)
                    }
                }
                if !compact {
                    Text(asset.displayName)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 6)
            if !compact {
                Text(asset.kind.title)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            AddButton(added: added) { onAdd?() ?? model.toggleWatch(asset) }
        }
        .padding(.horizontal, 8)
        .frame(height: compact ? 36 : 48)
        .background(.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: 12, style: .continuous))
        .onHover { hovering in withAnimation(Motion.hover) { self.hovering = hovering } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(asset.label), \(asset.displayName), \(asset.kind.title)")
    }
}

/// `plus` to add; a gold check once it is in the watchlist (tap again to remove).
struct AddButton: View {
    let added: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: added ? "checkmark" : "plus")
                .font(.system(size: 11, weight: .bold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(added ? AnyShapeStyle(Palette.gold) : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 26)
                .contentShape(.circle)
        }
        .buttonStyle(PressScale())
        .capsuleLayer(radius: 13)
        .overlay { Circle().strokeBorder(Palette.gold.opacity(added ? 0.6 : 0), lineWidth: 1) }
        .accessibilityLabel(L10n.text(added ? "从自选移除" : "加入自选"))
    }
}

/// Signed-in only: the cached symbols of the user's TradingView lists that Koban does not follow yet.
/// Reads nothing from TradingView; it only shows what the last manual sync stored.
struct TradingViewSuggestions: View {
    @Environment(AppModel.self) private var model
    @State private var showsAll = false

    var body: some View {
        let symbols = suggestions
        if model.account.state == .signedIn, !symbols.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("来自 TradingView"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                VStack(spacing: 0) {
                    ForEach(showsAll ? symbols : Array(symbols.prefix(8)), id: \.self) { symbol in
                        AssetResultRow(asset: model.resolved[symbol] ?? placeholder(symbol), compact: true) {
                            Task { _ = await model.importSymbols([symbol]) }
                        }
                    }
                }
                if symbols.count > 8 {
                    Button(L10n.text(showsAll ? "收起" : "显示全部")) { withAnimation(Motion.spring) { showsAll.toggle() } }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.bottom, 8)
            .task(id: symbols) { model.resolveForDisplay(symbols) }
        }
    }

    private var suggestions: [String] {
        var seen = Set<String>()
        return model.account.watchlists
            .flatMap { $0.symbols ?? [] }
            .filter { !model.contains($0) && seen.insert($0).inserted }
    }

    /// Shown while the symbol resolves, or if it never does.
    private func placeholder(_ symbol: String) -> Asset {
        let parts = symbol.split(separator: ":", maxSplits: 1).map(String.init)
        let ticker = parts.last ?? symbol
        return Asset(id: symbol, ticker: ticker, name: symbol, kind: .other, exchange: parts.count > 1 ? parts[0] : "", currency: "", logos: [])
    }
}
