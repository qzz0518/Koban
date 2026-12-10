import AppKit
import KobanCore
import Observation
import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, market, sources, menubar, panel, appearance, watchlist, converter, about
    var id: String { rawValue }
}

enum SearchState: Equatable {
    case loading
    case results(SearchResults)
    case failed(String)
}

enum ChartState: Equatable {
    case loading
    case loaded([Candle])
    case failed
}

/// Pre-downsampled 64-point sparkline series computed once per chart load so ticking rows do O(1) work.
struct SparklineData: Equatable {
    let values: [Double]
    let min: Double
    let max: Double

    static func build(from candles: [Candle]) -> SparklineData? {
        guard !candles.isEmpty else { return nil }
        let count = candles.count
        let bucket = Swift.max(1, count / 64)
        var values: [Double] = []
        values.reserveCapacity((count + bucket - 1) / bucket)
        var low = Double.infinity
        var high = -Double.infinity
        var start = 0
        while start < count {
            let end = Swift.min(start + bucket, count)
            var sum = 0.0
            for i in start..<end { sum += candles[i].close }
            let avg = sum / Double(end - start)
            values.append(avg)
            if avg < low { low = avg }
            if avg > high { high = avg }
            start = end
        }
        return SparklineData(values: values, min: low, max: high)
    }
}

/// Per-(symbol, range) observable chart cell so loading one chart only invalidates its own row/card.
@MainActor
@Observable
final class ChartSlot {
    var state: ChartState?
    var sparkline: SparklineData?
}

/// Isolated pointer tracker so 120 Hz mouse movement only shifts the mascot's eyes and never
/// invalidates `Identity`, `PanelHeader`, or `AppModel`.
@MainActor
@Observable
final class PointerTracker {
    var x: CGFloat = 0

    func update(_ raw: CGFloat) {
        let clamped = max(-1, min(1, raw))
        // Quantize to ~30 steps across the panel (~0.25 pt eye travel); skips redundant frames.
        if abs(clamped - x) >= 0.03 {
            x = clamped
        }
    }
}

/// Deduplicated watchlist summary: updated on quote batches and only notifies SwiftUI when
/// counts, leader, mood, or feed status actually change.
struct WatchlistSummary: Equatable {
    var up: Int = 0
    var down: Int = 0
    var leaderLabel: String?
    var mood: MascotMood = .neutral
    var feedText: String = L10n.text("连接中…")
    var feedLive: Bool = false
}

/// Owns everything the interface reads: choices, market data, updates, login item, TradingView account,
/// and the panel's transient state (search, spotlight, converter editing).
@MainActor
@Observable
final class AppModel {
    let preferences: Preferences
    let market: Market
    let account: TradingViewAccount
    let longbridge: LongbridgeAccount
    @ObservationIgnored let updater = AppUpdater()
    @ObservationIgnored let loginItem = LoginItem()
    /// Where preferences live; a private suite under `-KobanDefaults`.
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let debug: DebugOptions
    /// Isolated mouse X tracker for the mascot's eyes.
    @ObservationIgnored let pointer = PointerTracker()

    // MARK: Panel state

    /// Drives the open/close animation; the window itself is ordered in and out around it.
    var panelPresented = false
    /// 0 → 1 as the rows rise on the first open; `riseSettled` drops the effect once it is over.
    var riseProgress: Double = 1
    var riseSettled = true
    @ObservationIgnored var opensSoFar = 0
    var searchActive = false
    var searchText = ""
    /// The search's kind filter; nil shows every kind.
    var searchKind: Asset.Kind?
    var search: SearchState = .loading
    /// The asset lifted into the spotlight card.
    var spotlightID: String?
    /// The row the arrow keys are on.
    var keyboardRow: String?
    /// Bumped to flip the mascot's coin.
    var coinFlips = 0
    var toast: String?

    /// Memoized summary read by `Identity`, `MoodGlow`, `IdentityRow`, and `MarketPane`.
    private(set) var summary = WatchlistSummary()
    /// Cached partitioned watchlist arrays for `MainBody` and keyboard navigation.
    private(set) var pinnedAssets: [Asset] = []
    private(set) var otherAssets: [Asset] = []
    /// Cached menu bar assets in `preferences.menuBar` display order (O(1) read for `StatusItemContentView`).
    private(set) var menuBarAssets: [Asset] = []
    private var watchlistIDs: Set<String> = []
    private var pinnedIDs: Set<String> = []

    // MARK: Status item

    /// How far the item has stepped down for lack of room in the menu bar: 0 the chosen layout, 1 the carousel,
    /// 2 the mascot alone. The saved layout is kept.
    var menuBarCompaction = 0
    /// Whether the menu bar holding the item is dark; it follows the wallpaper, not 颜色方案.
    var menuBarIsDark = false

    // MARK: Converter

    var converterSource: String { didSet { defaults.set(converterSource, forKey: "converterSource") } }
    var amountText: String
    var isEditingAmount = false
    var hoveredCell: String?

    @ObservationIgnored var showSettings: (SettingsPane?) -> Void = { _ in }
    @ObservationIgnored var closePanel: () -> Void = {}

    @ObservationIgnored private var chartSlots: [ChartKey: ChartSlot] = [:]
    @ObservationIgnored private var fetchedAt: [ChartKey: Date] = [:]
    private(set) var resolved: [String: Asset] = [:]
    @ObservationIgnored private var resolving: Set<String> = []
    @ObservationIgnored private var dayHighs: [String: Double] = [:]

    struct ChartKey: Hashable {
        let id: String
        let range: ChartRange
    }

    init() {
        debug = DebugOptions()
        defaults = debug.defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        let preview = ProcessInfo.processInfo.environment["KOBAN_PREVIEW"] == "1"
        market = preview ? .preview() : Market()
        account = preview && !debug.signedOut ? .preview() : TradingViewAccount(defaults: defaults)
        longbridge = preview ? .preview() : LongbridgeAccount(defaults: defaults)
        preferences = Preferences(defaults: defaults)
        debug.seed(preferences)
        market.extendedHoursEnabled = preferences.showsExtendedHours
        // Signed in to Longbridge before 数据源 existed: keep its prices coming.
        if defaults.object(forKey: "enabledSources") == nil, longbridge.state == .signedIn { preferences.useFirst(.longbridge) }
        // Before the first `track`, so a TradingView switched off never connects.
        market.sources = preferences.activeSources
        HTTP.use(preferences.proxy)
        converterSource = defaults.string(forKey: "converterSource") ?? "USD"
        amountText = ""
        amountText = Format.editable(preferences.converterAmount, currency: Currency.named(source) ?? Currency.fiat[0])
        if let id = debug.expand { spotlightID = id }
        if let text = debug.search { searchActive = true; searchText = text }
        if let edit = debug.converterEdit?.split(separator: ":"), edit.count == 2 {
            converterSource = String(edit[0])
            amountText = String(edit[1])
            isEditingAmount = true
        }
        // `-KobanFlipScheme light`: changes the 颜色方案 preference 3 s in, to check it applies without a relaunch.
        if let flip = UserDefaults.standard.string(forKey: "KobanFlipScheme").flatMap(Preferences.Appearance.init(rawValue:)) {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.preferences.appearance = flip
            }
        }
        rebuildWatchlistCaches()
        recomputeSummary()
        observe()
    }

    private func observe() {
        // Direct batch callback from Market — zero extra Observations loop waking up per tick.
        market.onQuotesBatch = { [weak self] changed in
            guard let self else { return }
            self.recomputeSummary()
            // Only track pinned day highs for coin flips while the panel is visible.
            if self.panelPresented && !changed.isEmpty {
                let pinnedIDs = self.pinnedIDs
                var flipped = false
                for (id, quote) in changed where pinnedIDs.contains(id) {
                    let high = quote.high ?? quote.price
                    if let previous = self.dayHighs[id], high > previous, !flipped {
                        self.coinFlips += 1
                        flipped = true
                    }
                    self.dayHighs[id] = high
                }
            }
        }

        observeChanges({ [weak self] in self?.preferences.trackedSymbols }) { [weak self] symbols in
            self?.market.track(symbols)
        }
        // Pinned ids must always point into the watchlist; also keep O(1) caches in sync.
        observeChanges({ [weak self] () -> ([Asset], [String])? in
            guard let self else { return nil }
            return (self.preferences.watchlist, self.preferences.menuBar)
        }) { [weak self] _ in
            guard let self else { return }
            let ids = Set(self.preferences.watchlist.map(\.id))
            if self.preferences.menuBar.contains(where: { !ids.contains($0) }) {
                self.preferences.menuBar.removeAll { !ids.contains($0) }
            }
            if let id = self.spotlightID, !ids.contains(id) { self.spotlightID = nil }
            self.rebuildWatchlistCaches()
            self.recomputeSummary()
        }
        observeChanges({ [weak self] in self?.market.feedState }) { [weak self] _ in
            self?.recomputeSummary()
        }
        observeChanges({ [weak self] in self?.preferences.activeSources }) { [weak self] in self?.market.sources = $0 }
        observeChanges({ [weak self] in self?.preferences.refreshSeconds }) { [weak self] seconds in
            self?.market.publishInterval = seconds
        }
        observeChanges({ [weak self] in self?.preferences.logosViaMirror }) { LogoStore.shared.mirrorOnly = $0 }
        observeChanges({ [weak self] in self?.longbridge.state }) { [weak self] state in
            guard let self else { return }
            self.market.useLongbridge(state == .signedIn ? self.longbridge : nil)
        }
        // `Proxy??`: a nil read would end the observation, and "no proxy" is nil.
        var appliedProxy = preferences.proxy
        observeChanges({ [weak self] in self.map { $0.preferences.proxy } }) { [weak self] proxy in
            guard proxy != appliedProxy else { return }
            appliedProxy = proxy
            HTTP.use(proxy)
            self?.market.reconnect()
        }
        observeChanges({ [weak self] in self?.preferences.showsExtendedHours }) { [weak self] enabled in
            guard let self else { return }
            let changed = self.market.extendedHoursEnabled != enabled
            self.market.extendedHoursEnabled = enabled
            self.recomputeSummary()
            guard changed else { return }
            let stale = self.fetchedAt.keys.filter(\.range.isIntraday)
            for key in stale { self.fetchedAt.removeValue(forKey: key) }
            if self.panelPresented {
                self.refreshSparklines()
                if let id = self.spotlightID {
                    for key in stale where key.id == id { Task { await self.loadChart(id, key.range, force: true) } }
                }
            }
        }
        observeChanges({ [weak self] in self?.preferences.appearance }) { [weak self] appearance in
            guard let self else { return }
            // The menu bar item keeps following the menu bar; everything the app draws follows this.
            NSApp.appearance = self.debug.appearance ?? appearance.nsAppearance
        }
    }

    private func rebuildWatchlistCaches() {
        let watchlist = preferences.watchlist
        let menuBar = preferences.menuBar
        let nextWatchlistIDs = Set(watchlist.map(\.id))
        let nextPinnedIDs = Set(menuBar)
        if watchlistIDs != nextWatchlistIDs { watchlistIDs = nextWatchlistIDs }
        if pinnedIDs != nextPinnedIDs { pinnedIDs = nextPinnedIDs }
        var pinned: [Asset] = []
        var others: [Asset] = []
        pinned.reserveCapacity(menuBar.count)
        others.reserveCapacity(watchlist.count)
        var byID: [String: Asset] = [:]
        byID.reserveCapacity(watchlist.count)
        for asset in watchlist {
            byID[asset.id] = asset
            if nextPinnedIDs.contains(asset.id) {
                pinned.append(asset)
            } else {
                others.append(asset)
            }
        }
        let barAssets = menuBar.compactMap { byID[$0] }
        if pinnedAssets != pinned { pinnedAssets = pinned }
        if otherAssets != others { otherAssets = others }
        if menuBarAssets != barAssets { menuBarAssets = barAssets }
    }

    private func recomputeSummary() {
        let quotes = market.quotes
        let watchlist = preferences.watchlist
        let extendedHours = preferences.showsExtendedHours
        var up = 0
        var down = 0
        var leaderPercent = 0.0
        var leaderLabel: String?
        var anyDelayed = false
        var quotedCount = 0
        var allClosed = true

        for asset in watchlist {
            guard let q = quotes[asset.id] else { continue }
            let d = q.display(extendedHours: extendedHours)
            quotedCount += 1
            if d.session != .closed { allClosed = false }
            if q.delay > 0 { anyDelayed = true }
            if d.change > 0 { up += 1 } else if d.change < 0 { down += 1 }
            if d.changePercent > leaderPercent {
                leaderPercent = d.changePercent
                leaderLabel = asset.label
            }
        }

        let conn = connection
        let mood: MascotMood
        if let forced = debug.mood {
            mood = forced
        } else if conn == .offline || (quotedCount > 0 && allClosed) {
            mood = .sleepy
        } else if preferences.menuBar.contains(where: { (quotes[$0]?.display(extendedHours: extendedHours).changePercent ?? 0) < -2 }) {
            mood = .worried
        } else if up > down * 2 && up >= 2 {
            mood = .happy
        } else {
            mood = .neutral
        }

        let feedText: String
        let feedLive: Bool
        switch conn {
        case .connecting:
            feedText = L10n.text("连接中…")
            feedLive = false
        case .offline:
            feedText = L10n.text("离线")
            feedLive = false
        case .live:
            feedText = L10n.text(anyDelayed ? "延迟" : "实时")
            feedLive = true
        }

        let next = WatchlistSummary(
            up: up,
            down: down,
            leaderLabel: leaderLabel,
            mood: mood,
            feedText: feedText,
            feedLive: feedLive
        )
        if summary != next { summary = next }
    }

    /// Snapshots current day highs for pinned symbols when the panel opens.
    func seedDayHighs() {
        dayHighs.removeAll(keepingCapacity: true)
        for id in preferences.menuBar {
            if let q = market.quotes[id] {
                dayHighs[id] = q.high ?? q.price
            }
        }
    }

    /// Live while any data source in use delivers.
    var connection: Market.Connection { debug.connection ?? market.feedState }
    var trend: Trend { Trend(redUp: preferences.redUp) }
    var smartPrices: Bool { preferences.precision == .smart }
    var mood: MascotMood { summary.mood }

    // MARK: Watchlist

    @inline(__always) func contains(_ id: String) -> Bool { watchlistIDs.contains(id) }
    @inline(__always) func isPinned(_ id: String) -> Bool { pinnedIDs.contains(id) }

    func add(_ asset: Asset) {
        guard !contains(asset.id) else { return }
        watchlistIDs.insert(asset.id)
        preferences.watchlist.append(asset)
        coinFlips += 1
    }

    func remove(_ id: String) {
        watchlistIDs.remove(id)
        preferences.watchlist.removeAll { $0.id == id }
    }

    func toggleWatch(_ asset: Asset) {
        contains(asset.id) ? remove(asset.id) : add(asset)
    }

    func togglePin(_ id: String) {
        if isPinned(id) {
            pinnedIDs.remove(id)
            preferences.menuBar.removeAll { $0 == id }
        } else if contains(id) {
            pinnedIDs.insert(id)
            preferences.menuBar.append(id)
            coinFlips += 1
        }
    }

    func moveToTop(_ id: String) {
        guard let index = preferences.watchlist.firstIndex(where: { $0.id == id }), index > 0 else { return }
        var list = preferences.watchlist
        let item = list.remove(at: index)
        list.insert(item, at: 0)
        preferences.watchlist = list
    }

    func openTradingView(_ id: String) {
        var components = URLComponents(string: "https://www.tradingview.com/chart/")!
        components.queryItems = [URLQueryItem(name: "symbol", value: id)]
        if let url = components.url { NSWorkspace.shared.open(url) }
    }

    func copyPrice(_ asset: Asset) {
        guard let quote = market.quotes[asset.id] else { return }
        let display = quote.display(extendedHours: preferences.showsExtendedHours)
        copy(PriceText.string(display.price, scale: quote.priceScale, smart: smartPrices))
    }

    func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        showToast(L10n.text("已拷贝"))
    }

    func showToast(_ text: String) {
        withAnimation(Motion.spring) { toast = text }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            if toast == text { withAnimation(Motion.close) { toast = nil } }
        }
    }

    /// Adds the assets behind `symbols` that are not in the watchlist yet. Returns (added, already there).
    func importSymbols(_ symbols: [String]) async -> (added: Int, existing: Int) {
        var existing = 0
        var fresh: [String] = []
        for s in symbols {
            if contains(s) { existing += 1 } else { fresh.append(s) }
        }
        guard !fresh.isEmpty else { return (0, existing) }
        let assets = await market.resolve(fresh)
        let toAdd = assets.filter { !contains($0.id) }
        if !toAdd.isEmpty {
            var list = preferences.watchlist
            for asset in toAdd {
                watchlistIDs.insert(asset.id)
                list.append(asset)
            }
            preferences.watchlist = list
            coinFlips += 1
        }
        return (toAdd.count, existing)
    }

    func resolveForDisplay(_ symbols: [String]) {
        let missing = symbols.filter { resolved[$0] == nil && !resolving.contains($0) }
        guard !missing.isEmpty else { return }
        resolving.formUnion(missing)
        Task {
            let assets = await market.resolve(missing)
            for asset in assets { resolved[asset.id] = asset }
        }
    }

    // MARK: Search

    func runSearch(_ query: String) async {
        if case .results = search {} else { search = .loading }
        do {
            let results = try await market.search(query)
            guard !Task.isCancelled else { return }
            search = .results(results)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            search = .failed(Self.describe(error))
        }
    }

    static func describe(_ error: Error) -> String {
        switch error as? MarketError {
        case .offline?: L10n.text("没有连上 TradingView，请检查网络。")
        case .timeout?: L10n.text("TradingView 没有及时响应。")
        case .unknownSymbol?: L10n.text("TradingView 不认识这个代码。")
        case .server(let message)?: message
        case nil: error.localizedDescription
        }
    }

    // MARK: Charts

    func chartSlot(_ id: String, _ range: ChartRange) -> ChartSlot {
        let key = ChartKey(id: id, range: range)
        if let existing = chartSlots[key] { return existing }
        let created = ChartSlot()
        chartSlots[key] = created
        return created
    }

    func chart(_ id: String, _ range: ChartRange) -> ChartState? {
        chartSlot(id, range).state
    }

    func sparklineData(_ id: String) -> SparklineData? {
        chartSlot(id, .day).sparkline
    }

    /// Fetches unless a result younger than the 走势图刷新间隔 is cached; keeps the old result while refreshing.
    func loadChart(_ id: String, _ range: ChartRange, force: Bool = false) async {
        let key = ChartKey(id: id, range: range)
        let slot = chartSlot(id, range)
        // A 1- or 4-hour window would visibly lag behind a 5-minute cache.
        let maxAge = force ? 0 : range == .hour || range == .fourHours ? min(60, preferences.chartRefreshMinutes * 60) : preferences.chartRefreshMinutes * 60
        if let fetched = fetchedAt[key], Date().timeIntervalSince(fetched) < maxAge, case .loaded? = slot.state { return }
        if slot.state == nil || slot.state == .failed { slot.state = .loading }
        fetchedAt[key] = Date()
        do {
            if debug.chartsFail { throw MarketError.offline }
            let candles = try await market.candles(for: id, range: range, extendedHours: preferences.showsExtendedHours)
            slot.state = .loaded(candles)
            if range == .day {
                slot.sparkline = SparklineData.build(from: candles)
            }
        } catch {
            fetchedAt[key] = nil
            slot.state = .failed
        }
    }

    /// Sparklines load when the panel opens and refresh at most every 走势图刷新间隔.
    func refreshSparklines() {
        for asset in preferences.watchlist {
            Task { await loadChart(asset.id, .day) }
        }
    }

    // MARK: Converter

    var converterCodes: [String] { preferences.converter }
    var source: String { converterCodes.contains(converterSource) ? converterSource : converterCodes.first ?? "USD" }
    var amount: Double { Format.parse(amountText) ?? 0 }

    /// Fine-grained dollar rate lookup subscribing ONLY to the requested currency's `QuoteSlot`.
    private func dollarsPer(_ currency: Currency) -> Double? {
        guard let symbol = currency.usdSymbol else { return 1 }
        guard let price = market.quote(for: symbol)?.price, price > 0 else { return nil }
        return currency.isCrypto ? price : 1 / price
    }

    func converterValue(_ code: String) -> Double? {
        if code == source { return amount }
        guard let from = Currency.named(source), let to = Currency.named(code),
              let src = dollarsPer(from), let dst = dollarsPer(to) else { return nil }
        return amount * src / dst
    }

    func converterText(_ code: String) -> String? {
        if code == source, isEditingAmount { return amountText.isEmpty ? "0" : amountText }
        guard let value = converterValue(code), let currency = Currency.named(code) else { return nil }
        return Format.amount(value, currency: currency)
    }

    func converterRate(from: String, to: String) -> Double? {
        guard let f = Currency.named(from), let t = Currency.named(to),
              let src = dollarsPer(f), let dst = dollarsPer(t) else { return nil }
        return src / dst
    }

    /// Clicking a cell makes it the source with its current value, ready to edit from the end.
    func beginEditing(_ code: String) {
        if code != source, let value = converterValue(code), let currency = Currency.named(code) {
            amountText = Format.editable(value, currency: currency)
        }
        withAnimation(Motion.spring) { converterSource = code }
        isEditingAmount = true
    }

    func endEditing() {
        guard isEditingAmount else { return }
        isEditingAmount = false
        if amountText.isEmpty { amountText = "0" }
    }

    /// One keystroke into the source amount. A first digit outside editing starts a fresh amount.
    func typeAmount(_ character: Character) {
        if !isEditingAmount {
            isEditingAmount = true
            amountText = ""
        }
        if character == "." || character == "," {
            if !amountText.contains(".") { amountText += amountText.isEmpty ? "0." : "." }
        } else if character.isNumber, amountText.count < 16 {
            amountText = amountText == "0" ? String(character) : amountText + String(character)
        }
    }

    func deleteAmountCharacter() {
        if !isEditingAmount { isEditingAmount = true }
        if !amountText.isEmpty { amountText.removeLast() }
    }

    func pasteAmount(_ text: String) {
        guard let value = Format.parse(text) else { return }
        isEditingAmount = true
        amountText = Format.editable(value, currency: Currency.named(source) ?? Currency.fiat[0])
    }

    func replaceCurrency(_ code: String, with new: String) {
        guard let index = preferences.converter.firstIndex(of: code) else { return }
        preferences.converter[index] = new
        if converterSource == code { converterSource = new }
    }

    func removeCurrency(_ code: String) {
        guard preferences.converter.count > 1 else { return }
        preferences.converter.removeAll { $0 == code }
    }

    func addCurrency(_ code: String) {
        guard preferences.converter.count < Preferences.converterLimit, !preferences.converter.contains(code) else { return }
        preferences.converter.append(code)
    }

    /// 送入换算: the pair's base becomes the source; its quote joins the tray if there is room.
    func sendToConverter(_ asset: Asset) {
        guard let pair = asset.currencyPair else { return }
        withAnimation(Motion.spring) {
            var next = preferences.converter
            if !next.contains(pair.base) {
                if next.count >= Preferences.converterLimit { next[0] = pair.base } else { next.insert(pair.base, at: 0) }
            }
            if !next.contains(pair.quote), next.count < Preferences.converterLimit {
                next.append(pair.quote)
            }
            if next != preferences.converter { preferences.converter = next }
            converterSource = pair.base
            amountText = "1"
            isEditingAmount = false
            preferences.showsTray = true
        }
        showToast(L10n.format("已送入换算：%@", pair.base))
    }
}

extension Preferences.Appearance {
    var nsAppearance: NSAppearance? {
        switch self {
        case .auto: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// Launch arguments for screenshots and development. Harmless in release.
struct DebugOptions {
    let show: String?
    let expand: String?
    let appearance: NSAppearance?
    let settingsPane: SettingsPane?
    let defaultsSuite: String?
    let seed: String?
    let search: String?
    let range: ChartRange?
    let scrub: Double?
    let connection: Market.Connection?
    let chartsFail: Bool
    let signedOut: Bool
    let converterEdit: String?
    let logsFrames: Bool
    let mood: MascotMood?
    let look: CGFloat?
    let hoverRow: String?
    let hoverCell: String?
    let shareCardPath: String?
    let keys: String?
    /// Screen x the panel centres on, so screenshots can avoid other windows.
    let panelX: CGFloat?

    init(_ defaults: UserDefaults = .standard) {
        show = defaults.string(forKey: "KobanShow")
        expand = defaults.string(forKey: "KobanExpand")
        appearance = switch defaults.string(forKey: "KobanAppearance") {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
        settingsPane = defaults.string(forKey: "KobanSettingsTab").flatMap(SettingsPane.init(rawValue:))
        defaultsSuite = defaults.string(forKey: "KobanDefaults")
        seed = defaults.string(forKey: "KobanSeed")
        search = defaults.string(forKey: "KobanSearch")
        range = defaults.string(forKey: "KobanRange").flatMap(ChartRange.init(rawValue:))
        scrub = defaults.object(forKey: "KobanScrub") == nil ? nil : defaults.double(forKey: "KobanScrub")
        connection = switch defaults.string(forKey: "KobanConnection") {
        case "offline": .offline
        case "connecting": .connecting
        default: nil
        }
        chartsFail = defaults.bool(forKey: "KobanChartsFail")
        signedOut = defaults.bool(forKey: "KobanSignedOut")
        converterEdit = defaults.string(forKey: "KobanConverterEdit")
        logsFrames = defaults.bool(forKey: "KobanLogFrames")
        mood = defaults.string(forKey: "KobanMood").flatMap(MascotMood.init(rawValue:))
        look = defaults.object(forKey: "KobanLook") == nil ? nil : CGFloat(defaults.double(forKey: "KobanLook"))
        hoverRow = defaults.string(forKey: "KobanHoverRow")
        hoverCell = defaults.string(forKey: "KobanHoverCell")
        shareCardPath = defaults.string(forKey: "KobanShareCard")
        keys = defaults.string(forKey: "KobanKeys")
        // Launch arguments cannot start a value with "-", so x counts from the left edge of display `KobanPanelScreen`.
        panelX = defaults.object(forKey: "KobanPanelX") == nil ? nil : CGFloat(defaults.double(forKey: "KobanPanelX"))
            + (NSScreen.screens.indices.contains(defaults.integer(forKey: "KobanPanelScreen")) ? NSScreen.screens[defaults.integer(forKey: "KobanPanelScreen")].frame.minX : 0)
    }

    /// Capture runs must never take keyboard focus from whatever the user is doing.
    var isCapture: Bool { show != nil }

    /// Capture windows go to a secondary display when there is one, away from where the user works.
    @MainActor static func placeForCapture(_ window: NSWindow) {
        let screen = NSScreen.screens.dropFirst().first ?? NSScreen.screens[0]
        let frame = screen.visibleFrame
        window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
    }

    /// Comma-separated states, e.g. `empty`, `short`, `nopin`, `carousel`, `twoline`, `labels`, `redup`, `wide`, `mono`, `amount`, `compact`, `candles`, `notray`, `nomascot`, `full`.
    @MainActor func seed(_ preferences: Preferences) {
        guard let seed else { return }
        for part in seed.split(separator: ",") {
            switch part {
            case "empty":
                preferences.watchlist = []
                preferences.menuBar = []
            case "short":
                preferences.watchlist = Array(Asset.defaults.prefix(3))
                preferences.menuBar = ["BINANCE:BTCUSDT"]
            case "nopin": preferences.menuBar = []
            case "carousel": preferences.layout = .carousel
            case "twoline": preferences.layout = .twoLine
            case "labels": preferences.showsLabel = true
            case "redup": preferences.redUp = true
            case "wide": preferences.menuBar = ["BINANCE:BTCUSDT", "FX_IDC:USDJPY", "TVC:GOLD"]
            case "mono": preferences.menuBarColoring = .mono
            case "amount": preferences.changeDisplay = .amount
            case "compact": preferences.density = .compact
            case "candles": preferences.chartStyle = .candles
            case "notray": preferences.showsTray = false
            case "nomascot": preferences.showsMascot = false
            case "full": preferences.precision = .full
            case "four": preferences.converter = ["USD", "JPY", "CNY", "EUR"]
            default: break
            }
        }
    }
}
