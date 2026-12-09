import Foundation
import Observation
import Synchronization

/// Per-symbol observable quote cell so SwiftUI views watching one symbol
/// do not invalidate when unrelated symbols tick.
@MainActor
@Observable
public final class QuoteSlot {
    public internal(set) var quote: Quote?

    init(_ quote: Quote? = nil) {
        self.quote = quote
    }
}

/// The one door to market data. The app reads `quotes` (or fine-grained `quote(for:)`),
/// says which symbols it wants with `track`, and asks for history and search on demand.
///
/// Data comes from TradingView's public, unofficial endpoints: one WebSocket for
/// quotes and history, plain HTTP for search. Nothing TradingView-specific leaks
/// past this class. Anonymous access means many exchanges arrive delayed
/// (`Quote.delay`), and crypto's daily change counts from 00:00 UTC.
///
/// `Market.preview()` serves canned, gently moving data with no network, for
/// building and screenshotting the interface.
@MainActor
@Observable
public final class Market {
    public enum Connection: Sendable, Equatable { case connecting, live, offline }

    /// Latest quote per tracked symbol. Updates are coalesced to about one per
    /// second, and the last known quotes stay while offline.
    public private(set) var quotes: [String: Quote] = [:]
    public private(set) var connection: Connection = .connecting
    /// Seconds between publishes of `quotes`; changes take effect on the next tick.
    /// Ticks in between are merged, so a slower rate costs less work, not data.
    @ObservationIgnored public var publishInterval: Double = 1 {
        didSet { feedBuffer.setInterval(publishInterval) }
    }
    /// Whether overnight (`BOATS:*`) shadow quotes are subscribed and merged into US equity quotes.
    @ObservationIgnored public var extendedHoursEnabled: Bool = true {
        didSet {
            guard extendedHoursEnabled != oldValue else { return }
            feedBuffer.setExtendedHoursEnabled(extendedHoursEnabled)
            if !isPreview, socket != nil {
                syncSocketSymbols()
            }
        }
    }
    /// Monotonically increasing revision bumped on every published quote batch.
    public private(set) var quotesVersion: Int = 0
    /// Optional direct hook invoked on `@MainActor` right after each published batch.
    @ObservationIgnored public var onQuotesBatch: (([(String, Quote)]) -> Void)?

    @ObservationIgnored private var slots: [String: QuoteSlot] = [:]
    @ObservationIgnored private var isPreview = false
    @ObservationIgnored private var ticker: Task<Void, Never>?

    // Live feed state; untouched in preview.
    @ObservationIgnored private var socket: Socket?
    @ObservationIgnored private var tracked: Set<String> = []
    @ObservationIgnored private var subscribedOnSocket: Set<String> = []
    @ObservationIgnored private let feedBuffer = FeedBuffer()
    @ObservationIgnored private var charts: [String: ChartRequest] = [:]
    @ObservationIgnored private var lookups: [String: Lookup] = [:]
    @ObservationIgnored private var history: [String: (task: Task<[Candle], Error>, expires: Date)] = [:]
    @ObservationIgnored private var serial = 0

    private nonisolated static let quoteSession = "qs_koban"
    private static let requestTimeout: Duration = .seconds(15)

    public init() {}

    /// Fine-grained quote read: subscribes Observation ONLY to `symbol`,
    /// avoiding invalidation when other symbols update.
    public func quote(for symbol: String) -> Quote? {
        slot(for: symbol).quote
    }

    /// Returns the per-symbol observable slot directly (useful for AppKit/native observers).
    public func slot(for symbol: String) -> QuoteSlot {
        if let existing = slots[symbol] { return existing }
        let created = QuoteSlot(quotes[symbol])
        slots[symbol] = created
        return created
    }

    /// Replaces the set of symbols whose quotes stream. Safe to call repeatedly.
    public func track(_ symbols: Set<String>) {
        guard !isPreview else {
            var batch: [(String, Quote)] = []
            for symbol in symbols where quotes[symbol] == nil {
                let base = Double(abs(symbol.hashValue) % 90_000) / 100 + 1
                batch.append((symbol, Quote(price: base, change: base * 0.012, changePercent: 1.2, previousClose: base / 1.012, open: base * 0.99, high: base * 1.02, low: base * 0.98)))
            }
            if !batch.isEmpty { applyBatch(batch) }
            return
        }
        let socket = live()
        let removed = tracked.subtracting(symbols)
        tracked = symbols
        feedBuffer.setTracked(symbols)
        if !removed.isEmpty {
            var next = quotes
            for symbol in removed {
                next.removeValue(forKey: symbol)
                slots[symbol]?.quote = nil
            }
            quotes = next
            quotesVersion &+= 1
            onQuotesBatch?([])
        }
        syncSocketSymbols(using: socket)
    }

    /// History for one chart, oldest first. Results are cached for a minute
    /// (`.day`) or ten (longer ranges), and identical requests in flight share one fetch.
    public func candles(for symbol: String, range: ChartRange, extendedHours: Bool = false) async throws -> [Candle] {
        guard !isPreview else { return previewCandles(for: symbol, range: range, extendedHours: extendedHours) }
        let mode = chartSessionMode(for: symbol, range: range, extendedHours: extendedHours)
        let key = "\(symbol)|\(range.rawValue)|\(mode.rawValue)", now = Date()
        history = history.filter { $0.value.expires > now }
        if let cached = history[key] { return try await cached.task.value }
        let task = Task { try await self.fetchCandles(symbol, range: range, session: mode) }
        history[key] = (task, now.addingTimeInterval(range == .day ? 60 : 600))
        do {
            return try await task.value
        } catch {
            if history[key]?.task == task { history[key] = nil }
            throw error
        }
    }

    /// Symbol search across every asset class, with names in the user's language where TradingView has them.
    public func search(_ text: String) async throws -> [Asset] {
        guard !isPreview else {
            return Asset.defaults.filter { text.isEmpty || $0.id.localizedCaseInsensitiveContains(text) || $0.name.localizedCaseInsensitiveContains(text) }
        }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let (data, response) = try await URLSession.shared.data(for: Search.request(query, language: Wire.userLanguage))
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw MarketError.server("search answered HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return try Search.assets(from: data)
    }

    /// Looks up full asset records for raw symbols, dropping ones that do not exist.
    public func resolve(_ symbols: [String]) async -> [Asset] {
        guard !isPreview else { return Asset.defaults.filter { symbols.contains($0.id) } }
        var seen = Set<String>()
        let unique = symbols.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else { return [] }
        let socket = live()
        let session = nextID("qs")
        let found: [Asset] = await withCheckedContinuation { continuation in
            lookups[session] = Lookup(continuation: continuation, waiting: Set(unique))
            socket.send("quote_create_session", [session])
            socket.send("quote_set_fields", [session] + Wire.quoteFields)
            socket.send("quote_add_symbols", [session] + unique)
            Task { [weak self] in
                try? await Task.sleep(for: Self.requestTimeout)
                self?.finishLookup(session)
            }
        }
        socket.send("quote_delete_session", [session])
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return unique.compactMap { byID[$0] }
    }

    /// Drops the connection and opens a fresh one right away.
    public func reconnect() {
        guard !isPreview else { return }
        live().reconnect()
    }

    // MARK: - Live feed

    /// The socket, opened on first use so that `Market()` itself stays inert.
    private func live() -> Socket {
        if let socket { return socket }
        let socket = Socket()
        self.socket = socket
        socket.quoteSession = Self.quoteSession
        feedBuffer.setInterval(publishInterval)
        feedBuffer.setExtendedHoursEnabled(extendedHoursEnabled)
        feedBuffer.setFlushHandler { [weak self] batch in
            Task { @MainActor [weak self] in
                self?.applyBatch(batch)
            }
        }
        feedBuffer.setNightSyncHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncSocketSymbols()
            }
        }
        socket.onState = { [weak self] in self?.connection = $0 }
        socket.onOpen = { [weak self, weak socket] in
            guard let self, let socket else { return }
            socket.send("quote_create_session", [Self.quoteSession])
            socket.send("quote_set_fields", [Self.quoteSession] + Wire.quoteFields)
            let desired = self.feedBuffer.desiredSocketSymbols()
            self.subscribedOnSocket = desired
            if !desired.isEmpty {
                socket.send("quote_add_symbols", [Self.quoteSession] + desired.sorted())
            }
        }
        socket.onDrop = { [weak self] in self?.failAll() }
        let buffer = feedBuffer
        socket.onTypedMessage = { [weak self] message in
            // Fast path: regular quote ticks stay completely off `@MainActor` until the coalesced flush!
            if case .qsd(let session, let symbol, let ok, let delta, _) = message, session == Self.quoteSession {
                buffer.ingest(symbol: symbol, delta: delta, ok: ok)
                return
            }
            Task { @MainActor [weak self] in
                self?.handleControl(message)
            }
        }
        socket.start()
        return socket
    }

    private func syncSocketSymbols(using socket: Socket? = nil) {
        guard let socket = socket ?? self.socket else { return }
        let desired = feedBuffer.desiredSocketSymbols()
        let toRemove = subscribedOnSocket.subtracting(desired)
        let toAdd = desired.subtracting(subscribedOnSocket)
        subscribedOnSocket = desired
        if !toRemove.isEmpty {
            socket.send("quote_remove_symbols", [Self.quoteSession] + toRemove.sorted())
        }
        if !toAdd.isEmpty {
            socket.send("quote_add_symbols", [Self.quoteSession] + toAdd.sorted())
        }
    }

    private func chartSessionMode(for symbol: String, range: ChartRange, extendedHours: Bool) -> Wire.SessionMode {
        guard range == .day, extendedHours else { return .regular }
        let cap = feedBuffer.sessionCapabilities(for: symbol)
        if cap.known {
            if cap.supportsNight { return .full24h }
            if cap.supportsExtended { return .extended }
            return .regular
        }
        // Before the first quote snapshot arrives, default US equity exchanges to 24h;
        // TradingView falls back to regular automatically for symbols without 24h bars.
        if let colon = symbol.firstIndex(of: ":") {
            let exchange = symbol[..<colon]
            if exchange == "NASDAQ" || exchange == "NYSE" || exchange == "AMEX" || exchange == "ARCA" || exchange == "BATS" {
                return .full24h
            }
        }
        return .regular
    }

    /// Applies one coalesced batch of changed quotes on `@MainActor`:
    /// updates only the changed `QuoteSlot`s and mutates `quotes` once.
    private func applyBatch(_ batch: [(String, Quote)]) {
        guard !batch.isEmpty else { return }
        var changed: [(String, Quote)] = []
        changed.reserveCapacity(batch.count)
        var next = quotes
        for (symbol, quote) in batch {
            if next[symbol] != quote {
                next[symbol] = quote
                changed.append((symbol, quote))
            }
        }
        guard !changed.isEmpty else { return }
        quotes = next
        for (symbol, quote) in changed {
            if let existing = slots[symbol] {
                existing.quote = quote
            } else {
                slots[symbol] = QuoteSlot(quote)
            }
        }
        quotesVersion &+= 1
        onQuotesBatch?(changed)
    }

    private func handleControl(_ message: Wire.Message) {
        switch message {
        case .qsd(let session, let symbol, let ok, _, let assetFields):
            guard var lookup = lookups[session] else { return }
            if ok, let assetFields {
                lookup.fields[symbol, default: Wire.AssetFields()].merge(assetFields)
            }
            lookup.waiting.remove(symbol)
            lookups[session] = lookup
            if lookup.waiting.isEmpty { finishLookup(session) }
        case .symbolResolved(let session, let symbol):
            charts[session]?.symbol = symbol
        case .timescaleUpdate(let session, let candles):
            charts[session]?.candles.append(contentsOf: candles)
        case .seriesCompleted(let session):
            finishChart(session, nil)
        case .symbolError(let session):
            finishChart(session, .unknownSymbol(charts[session]?.name ?? ""))
        case .serverError(let session, let detail):
            finishChart(session, .server(detail))
        }
    }

    private func fetchCandles(_ symbol: String, range: ChartRange, session: Wire.SessionMode) async throws -> [Candle] {
        let plan = History.plan(range)
        var (candles, info) = try await series(symbol, resolution: plan.resolution, count: plan.count, session: session)
        if range == .all, candles.count < History.shortHistory {
            (candles, info) = try await series(symbol, resolution: "1W", count: 600, session: .regular)
        }
        return History.trim(candles, range: range, symbol: info)
    }

    /// One chart session per request: anonymous sessions take a single series
    /// each ("exceed limit of series in the session" for a second one).
    private func series(_ symbol: String, resolution: String, count: Int, session: Wire.SessionMode) async throws -> ([Candle], History.Symbol) {
        let socket = live()
        guard socket.isOpen else { throw MarketError.offline }
        let chartSession = nextID("cs")
        defer { socket.send("chart_delete_session", [chartSession]) }
        return try await withCheckedThrowingContinuation { continuation in
            charts[chartSession] = ChartRequest(name: symbol, continuation: continuation)
            socket.send("chart_create_session", [chartSession, ""])
            socket.send("resolve_symbol", [chartSession, "sym_1", Wire.symbolSpec(symbol, session: session)])
            // The last argument must be "": a range such as "1D" is a critical_error that kills the session.
            socket.send("create_series", [chartSession, "sds_1", "s1", "sym_1", resolution, count, ""])
            Task { [weak self] in
                try? await Task.sleep(for: Self.requestTimeout)
                self?.finishChart(chartSession, .timeout)
            }
        }
    }

    private func finishChart(_ session: String, _ error: MarketError?) {
        guard let request = charts.removeValue(forKey: session) else { return }
        if let error {
            request.continuation.resume(throwing: error)
        } else {
            request.continuation.resume(returning: (request.candles, request.symbol ?? History.Symbol(timeZone: .gmt, aroundTheClock: true)))
        }
    }

    private func finishLookup(_ session: String) {
        guard let lookup = lookups.removeValue(forKey: session) else { return }
        let language = Wire.userLanguage
        lookup.continuation.resume(returning: lookup.fields.map { $0.value.makeAsset(symbol: $0.key, language: language) })
    }

    /// The socket is gone, and with it every session waiting for an answer.
    private func failAll() {
        for session in Array(charts.keys) { finishChart(session, .offline) }
        for session in Array(lookups.keys) { finishLookup(session) }
    }

    private func nextID(_ prefix: String) -> String {
        serial += 1
        return "\(prefix)_\(serial)"
    }

    private struct ChartRequest {
        var name: String
        var continuation: CheckedContinuation<([Candle], History.Symbol), Error>
        var symbol: History.Symbol?
        var candles: [Candle] = []
    }

    private struct Lookup {
        var continuation: CheckedContinuation<[Asset], Never>
        var waiting: Set<String>
        var fields: [String: Wire.AssetFields] = [:]
    }

    /// Off-main thread-safe quote accumulator with event-driven coalesced flush (zero idle wakeups)
    /// and automatic `BOATS:<TICKER>` shadow tracking for US overnight sessions.
    private final class FeedBuffer: Sendable {
        struct SessionCapabilities: Sendable {
            var known = false
            var supportsExtended = false
            var supportsNight = false
        }

        private struct State {
            var tracked: Set<String> = []
            var states: [String: Wire.QuoteState] = [:]
            var nightShadows: Set<String> = []
            var nightParents: [String: Set<String>] = [:]
            var nightStates: [String: Wire.QuoteState] = [:]
            var failedNightSymbols: Set<String> = []
            var lastPublished: [String: Quote] = [:]
            var dirty: Set<String> = []
            var interval: Double = 1
            var extendedHoursEnabled = true
            var flushScheduled = false
            var onFlush: (@Sendable ([(String, Quote)]) -> Void)?
            var onNightSync: (@Sendable () -> Void)?
        }

        private let state = Mutex<State>(State())

        func setFlushHandler(_ handler: @escaping @Sendable ([(String, Quote)]) -> Void) {
            state.withLock { $0.onFlush = handler }
        }

        func setNightSyncHandler(_ handler: @escaping @Sendable () -> Void) {
            state.withLock { $0.onNightSync = handler }
        }

        func setInterval(_ interval: Double) {
            state.withLock { $0.interval = max(0.25, interval) }
        }

        func desiredSocketSymbols() -> Set<String> {
            state.withLock { $0.tracked.union($0.nightShadows) }
        }

        func sessionCapabilities(for symbol: String) -> SessionCapabilities {
            state.withLock { s in
                guard let st = s.states[symbol] else { return SessionCapabilities() }
                return SessionCapabilities(
                    known: st.subsessionsKnown,
                    supportsExtended: st.supportsExtended,
                    supportsNight: st.supportsNight
                )
            }
        }

        func setExtendedHoursEnabled(_ enabled: Bool) {
            let shouldFlush: Bool = state.withLock { s in
                s.extendedHoursEnabled = enabled
                if enabled {
                    for sym in s.tracked {
                        guard let st = s.states[sym], st.supportsNight,
                              let nightSym = Wire.nightSymbol(for: sym),
                              !s.failedNightSymbols.contains(nightSym) else { continue }
                        s.nightParents[nightSym, default: []].insert(sym)
                        s.nightShadows.insert(nightSym)
                        s.dirty.insert(sym)
                    }
                } else {
                    s.nightParents.removeAll()
                    s.nightShadows.removeAll()
                    s.nightStates.removeAll()
                    for (sym, published) in s.lastPublished where published.session == .overnight {
                        s.dirty.insert(sym)
                    }
                }
                guard !s.dirty.isEmpty, !s.flushScheduled else { return false }
                s.flushScheduled = true
                return true
            }
            if shouldFlush {
                Task.detached(priority: .utility) { [weak self] in
                    try? await Task.sleep(for: .milliseconds(10))
                    self?.flush()
                }
            }
        }

        func setTracked(_ symbols: Set<String>) {
            state.withLock { s in
                let removed = s.tracked.subtracting(symbols)
                s.tracked = symbols
                for sym in removed {
                    s.states.removeValue(forKey: sym)
                    s.lastPublished.removeValue(forKey: sym)
                    s.dirty.remove(sym)
                    if let nightSym = Wire.nightSymbol(for: sym) {
                        s.nightParents[nightSym]?.remove(sym)
                        if s.nightParents[nightSym]?.isEmpty == true {
                            s.nightParents.removeValue(forKey: nightSym)
                            s.nightShadows.remove(nightSym)
                            s.nightStates.removeValue(forKey: nightSym)
                        }
                    }
                }
            }
        }

        func ingest(symbol: String, delta: Wire.QuoteDelta, ok: Bool) {
            let action: (delay: Double?, sync: (@Sendable () -> Void)?) = state.withLock { s in
                if !ok {
                    if s.nightShadows.remove(symbol) != nil {
                        s.failedNightSymbols.insert(symbol)
                        s.nightParents.removeValue(forKey: symbol)
                        s.nightStates.removeValue(forKey: symbol)
                        return (nil, s.onNightSync)
                    }
                    return (nil, nil)
                }

                var nightChanged = false
                var touched = false
                var needsPromptFlush = false

                if s.tracked.contains(symbol) {
                    var st = s.states[symbol, default: Wire.QuoteState()]
                    st.apply(delta)
                    s.states[symbol] = st
                    s.dirty.insert(symbol)
                    touched = true
                    if s.lastPublished[symbol] == nil { needsPromptFlush = true }

                    if s.extendedHoursEnabled,
                       st.supportsNight,
                       let nightSym = Wire.nightSymbol(for: symbol),
                       !s.failedNightSymbols.contains(nightSym) {
                        s.nightParents[nightSym, default: []].insert(symbol)
                        if s.nightShadows.insert(nightSym).inserted {
                            nightChanged = true
                        }
                    }
                }

                if let parents = s.nightParents[symbol], !parents.isEmpty {
                    var nst = s.nightStates[symbol, default: Wire.QuoteState()]
                    nst.apply(delta)
                    s.nightStates[symbol] = nst
                    for parent in parents where s.tracked.contains(parent) {
                        s.dirty.insert(parent)
                        touched = true
                        if s.lastPublished[parent]?.session == .closed {
                            needsPromptFlush = true
                        }
                    }
                }

                let sync = nightChanged ? s.onNightSync : nil
                guard touched, !s.flushScheduled else { return (nil, sync) }
                s.flushScheduled = true
                // First quote (or night activation) publishes promptly (50 ms coalesce window);
                // steady-state updates respect `publishInterval`.
                return (needsPromptFlush ? 0.05 : s.interval, sync)
            }
            action.sync?()
            guard let delay = action.delay else { return }
            Task.detached(priority: .utility) { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                self?.flush()
            }
        }

        private func flush() {
            let result: ([(String, Quote)], (@Sendable ([(String, Quote)]) -> Void)?) = state.withLock { s in
                s.flushScheduled = false
                guard !s.dirty.isEmpty else { return ([], nil) }
                var batch: [(String, Quote)] = []
                batch.reserveCapacity(s.dirty.count)
                for symbol in s.dirty {
                    guard s.tracked.contains(symbol), let st = s.states[symbol] else { continue }
                    let nightState: Wire.QuoteState? = if s.extendedHoursEnabled, st.supportsNight, let nightSym = Wire.nightSymbol(for: symbol) {
                        s.nightStates[nightSym]
                    } else {
                        nil
                    }
                    if let quote = st.makeQuote(night: nightState, allowNight: s.extendedHoursEnabled),
                       s.lastPublished[symbol] != quote {
                        s.lastPublished[symbol] = quote
                        batch.append((symbol, quote))
                    }
                }
                s.dirty.removeAll(keepingCapacity: true)
                return (batch, s.onFlush)
            }
            if !result.0.isEmpty {
                result.1?(result.0)
            }
        }
    }

    // MARK: - Preview

    private func previewCandles(for symbol: String, range: ChartRange, extendedHours: Bool) -> [Candle] {
        let count = 120, last = quotes[symbol]?.display(extendedHours: extendedHours).price ?? 100
        var generator = SystemRandomNumberGenerator()
        var closes = [last]
        closes.reserveCapacity(count)
        for _ in 1..<count { closes.append(closes.last! * (1 + Double.random(in: -0.012...0.011, using: &generator))) }
        let step: TimeInterval = [.day: 720, .week: 5040, .month: 21_600, .quarter: 64_800, .year: 262_800, .all: 1_314_000][range]!
        let now = Date()
        return closes.reversed().enumerated().map { index, close in
            Candle(time: now.addingTimeInterval(-step * Double(count - 1 - index)), open: close, high: close * 1.004, low: close * 0.996, close: close)
        }
    }

    public static func preview() -> Market {
        let market = Market()
        market.isPreview = true
        market.connection = .live
        let samples: [String: Quote] = [
            "BINANCE:BTCUSDT": Quote(price: 47_909.12, change: 478.2, changePercent: 1.01, previousClose: 47_430.9, open: 47_428, high: 48_168, low: 46_550),
            "BINANCE:ETHUSDT": Quote(price: 2_614.35, change: -41.8, changePercent: -1.57, previousClose: 2_656.15, open: 2_655, high: 2_671, low: 2_588),
            "FX_IDC:USDJPY": Quote(price: 160.364, change: 0.313, changePercent: 0.2, previousClose: 160.051, open: 160.05, high: 160.67, low: 159.98, priceScale: 1000),
            "FX_IDC:CNYJPY": Quote(price: 24.056, change: 0.02, changePercent: 0.08, previousClose: 24.036, open: 24.04, high: 24.059, low: 24.034, priceScale: 1000),
            "FX_IDC:USDCNY": Quote(price: 6.6722, change: 0.0066, changePercent: 0.1, previousClose: 6.6656, priceScale: 10_000),
            "NASDAQ:AAPL": Quote(
                price: 349.46, change: 3.59, changePercent: 1.04, previousClose: 345.87,
                open: 348.84, high: 352.16, low: 345.33, session: .pre,
                extended: Quote.Extended(price: 352.40, change: 2.94, changePercent: 0.84, session: .pre)
            ),
            "TVC:GOLD": Quote(price: 3_773.6, change: -6.48, changePercent: -0.17, previousClose: 3_780.08, open: 3_779, high: 3_791, low: 3_764, priceScale: 10),
        ]
        market.applyBatch(Array(samples))
        market.ticker = Task { [weak market] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(max(1, market?.publishInterval ?? 1)))
                guard let market else { return }
                var batch: [(String, Quote)] = []
                batch.reserveCapacity(market.quotes.count)
                for (symbol, quote) in market.quotes where quote.session == .regular {
                    var next = quote
                    next.price *= 1 + Double.random(in: -0.0006...0.0006)
                    if let close = quote.previousClose {
                        next.change = next.price - close
                        next.changePercent = next.change / close * 100
                    }
                    batch.append((symbol, next))
                }
                market.applyBatch(batch)
            }
        }
        return market
    }
}
