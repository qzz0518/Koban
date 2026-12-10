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

    /// The data sources in use, in the user's order: each symbol takes its price (and chart) from the
    /// first one with a live one, else the first with any (数据源). See `Tencent` and `Longbridge`.
    @ObservationIgnored public var sources: [DataSource] = [.tradingView] {
        didSet { if sources != oldValue { sourcesChanged() } }
    }
    /// Tencent's and Longbridge's feeds: live after an answer with prices, offline after a failure.
    public private(set) var tencentState: Connection = .connecting
    public private(set) var longbridgeState: Connection = .connecting
    @ObservationIgnored private var tencentPoll: Task<Void, Never>?
    @ObservationIgnored private var tcSnapshots: [String: PriceSnapshot] = [:]
    @ObservationIgnored private var tcFetched: Date?
    /// The US extended-hours pages are one request per stock and lag 20–40 s anyway: fetched at most every 20 s.
    @ObservationIgnored private var tcLegsFetched: Date?
    @ObservationIgnored private var lbFetched: Date?
    /// US stocks' exchange-suffixed Tencent codes (`usAAPL.OQ`), which the chart pages need.
    @ObservationIgnored private var tcChartCodes: [String: String] = [:]

    // Longbridge's prices, while signed in and switched on; see `useLongbridge`.
    @ObservationIgnored private var longbridge: LongbridgeAccount?
    @ObservationIgnored private var longbridgePoll: Task<Void, Never>?
    /// TradingView's quotes as they came, for `resolved` to choose among the sources.
    @ObservationIgnored private var tvQuotes: [String: Quote] = [:]
    @ObservationIgnored private var lbSnapshots: [String: PriceSnapshot] = [:]
    /// Symbols Longbridge refused on their own; left to TradingView until the next sign-in.
    @ObservationIgnored private var lbRefused: Set<String> = []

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
        let removed = tracked.subtracting(symbols)
        tracked = symbols
        feedBuffer.setTracked(sources.contains(.tradingView) ? symbols : [])
        if !removed.isEmpty {
            var next = quotes
            for symbol in removed {
                next.removeValue(forKey: symbol)
                slots[symbol]?.quote = nil
                tvQuotes.removeValue(forKey: symbol)
                lbSnapshots.removeValue(forKey: symbol)
                tcSnapshots.removeValue(forKey: symbol)
            }
            quotes = next
            quotesVersion &+= 1
            onQuotesBatch?([])
        }
        if sources.contains(.tradingView) { syncSocketSymbols(using: live()) } else if socket != nil { syncSocketSymbols() }
    }

    /// Whether any source in use is delivering: the connection Koban shows.
    public var feedState: Connection {
        let states = sources.map { source in
            switch source {
            case .tradingView: connection
            case .tencent: tencentState
            case .longbridge: longbridge?.state == .signedIn ? longbridgeState : .offline
            }
        }
        return states.contains(.live) ? .live : states.contains(.connecting) ? .connecting : .offline
    }

    /// History for one chart, oldest first. Results are cached for a minute
    /// (intraday ranges) or ten (longer ranges), and identical requests in flight share one fetch.
    public func candles(for symbol: String, range: ChartRange, extendedHours: Bool = false) async throws -> [Candle] {
        guard !isPreview else { return previewCandles(for: symbol, range: range, extendedHours: extendedHours) }
        let mode = chartSessionMode(for: symbol, range: range, extendedHours: extendedHours)
        let key = "\(symbol)|\(range.rawValue)|\(mode.rawValue)", now = Date()
        history = history.filter { $0.value.expires > now }
        if let cached = history[key] { return try await cached.task.value }
        // The sources in order; one without this chart passes to the next.
        let task = Task {
            var failure: Error?
            for source in self.sources {
                do {
                    var candles: [Candle] = []
                    switch source {
                    case .tradingView:
                        candles = try await self.fetchCandles(symbol, range: range, session: mode)
                    case .tencent:
                        if let tencent = Tencent.code(for: symbol) {
                            candles = try await self.tencentCandles(symbol, code: tencent.code, inverted: tencent.inverted, range: range)
                        }
                    case .longbridge:
                        if let account = self.longbridge, account.state == .signedIn, let lb = Longbridge.symbol(for: symbol) {
                            candles = try await account.candles(lb, range: range, extendedHours: extendedHours,
                                                                zone: Tencent.zone(for: Tencent.code(for: symbol)?.code ?? "us"))
                        }
                    }
                    if candles.count >= 2 { return candles }
                } catch {
                    failure = failure ?? error
                }
            }
            if let failure { throw failure }
            return []
        }
        history[key] = (task, now.addingTimeInterval(range.isIntraday ? 60 : 600))
        do {
            return try await task.value
        } catch {
            if history[key]?.task == task { history[key] = nil }
            throw error
        }
    }

    /// Symbol search across every asset class, with names in the user's language where TradingView has them;
    /// Tencent's (US, Hong Kong and A-share stocks and funds) while TradingView is out of reach.
    public func search(_ text: String) async throws -> SearchResults {
        guard !isPreview else {
            return SearchResults(assets: Asset.defaults.filter { text.isEmpty || $0.id.localizedCaseInsensitiveContains(text) || $0.name.localizedCaseInsensitiveContains(text) })
        }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return SearchResults() }
        // Tencent always: Chinese names, ADRs, and it answers where TradingView is blocked. TradingView only
        // while its feed is up: switched off or unreachable, it would make every search wait out its timeout.
        var order: [DataSource] = connection == .live ? [.tradingView, .tencent] : [.tencent]
        if (sources.firstIndex(of: .tencent) ?? .max) < (sources.firstIndex(of: .tradingView) ?? .max) { order.reverse() }
        // Both at once: the slower one bounds the wait, not their sum.
        let useTV = order.contains(.tradingView), useTC = order.contains(.tencent)
        async let tv = useTV ? attempt(.tradingView, query) : nil
        async let tc = useTC ? attempt(.tencent, query) : nil
        let answers: [DataSource: Result<SearchResults, Error>] = [.tradingView: await tv, .tencent: await tc].compactMapValues { $0 }
        let found = order.compactMap { try? answers[$0]?.get() }
        if found.isEmpty {
            for source in order { if case .failure(let error)? = answers[source] { throw error } }
        }
        return Search.merge(found, chineseNames: Wire.userLanguage == "zh")
    }

    private func attempt(_ source: DataSource, _ query: String) async -> Result<SearchResults, Error>? {
        do {
            return .success(source == .tencent ? try await tencentSearch(query) : try await tradingViewSearch(query))
        } catch {
            return .failure(error)
        }
    }

    private func tradingViewSearch(_ query: String) async throws -> SearchResults {
        var request = Search.request(query, language: Wire.userLanguage)
        request.timeoutInterval = 8
        let (data, response) = try await HTTP.session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw MarketError.server("search answered HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return try Search.results(from: data)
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
        guard !isPreview, sources.contains(.tradingView) else { return }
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
        guard range.isIntraday, extendedHours else { return .regular }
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

    /// One coalesced batch of TradingView quotes, published with any Longbridge prices laid over them.
    private func applyBatch(_ batch: [(String, Quote)]) {
        for (symbol, quote) in batch { tvQuotes[symbol] = quote }
        publish(batch.compactMap { symbol, _ in resolved(symbol).map { (symbol, $0) } })
    }

    /// The first live quote among the sources in order, else the first quote at all.
    private func resolved(_ symbol: String) -> Quote? {
        let tv = tvQuotes[symbol]
        // TradingView's session while it is connected; the market clock otherwise.
        let session = connection == .live ? tv?.session : nil
        return DataSource.pick(sources.map { source in
            switch source {
            case .tradingView:
                return SourceQuote(quote: tv, live: isLive(.tradingView, symbol))
            case .tencent, .longbridge:
                let snapshot = source == .tencent ? tcSnapshots[symbol] : lbSnapshots[symbol]
                let quote = snapshot?.quote(base: tv, session: session, symbol: symbol, allowNight: extendedHoursEnabled)
                return SourceQuote(quote: quote, live: isLive(source, symbol) && quote?.delay == 0)
            }
        })
    }

    /// Real time and fetched within the last minute.
    private func isLive(_ source: DataSource, _ symbol: String) -> Bool {
        switch source {
        case .tradingView: return connection == .live && tvQuotes[symbol]?.delay == 0
        case .tencent: return tcSnapshots[symbol] != nil && (tcFetched?.timeIntervalSinceNow ?? -.infinity) > -60
        case .longbridge: return lbSnapshots[symbol] != nil && (lbFetched?.timeIntervalSinceNow ?? -.infinity) > -60
        }
    }

    /// Whether `source` is in use and no source ahead of it has a live price for `symbol`: only then is it asked.
    private func needs(_ source: DataSource, _ symbol: String) -> Bool {
        for candidate in sources {
            if candidate == source { return true }
            if isLive(candidate, symbol) { return false }
        }
        return false
    }

    private func sourcesChanged() {
        guard !isPreview else { return }
        history = [:]
        feedBuffer.setTracked(sources.contains(.tradingView) ? tracked : [])
        if sources.contains(.tradingView) {
            syncSocketSymbols(using: live())
        } else {
            tvQuotes = [:]
            socket?.stop()
            socket = nil
            subscribedOnSocket = []
            connection = .offline
        }
        restartTencent()
        restartLongbridge()
        publish(tracked.compactMap { symbol in resolved(symbol).map { (symbol, $0) } })
    }

    /// Updates only the changed `QuoteSlot`s and mutates `quotes` once.
    private func publish(_ batch: [(String, Quote)]) {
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

    // MARK: - Tencent

    private func restartTencent() {
        tencentPoll?.cancel()
        guard sources.contains(.tencent), !isPreview else {
            tencentState = .connecting
            tcSnapshots = [:]
            return
        }
        tencentPoll = Task { [weak self] in await self?.pollTencent() }
    }

    /// One `qt.gtimg.cn` call per refresh (2 s at the fastest, 30 s while those markets are shut) for
    /// the symbols no source ahead of Tencent has live, none while they all do; backs off on errors.
    private func pollTencent() async {
        var failures = 0
        while !Task.isCancelled, sources.contains(.tencent) {
            let symbols = tracked.filter { Tencent.code(for: $0) != nil && needs(.tencent, $0) }
            var wait = max(2, publishInterval)
            if !symbols.isEmpty {
                do {
                    let snapshots = try await fetchTencent(Array(symbols))
                    guard !Task.isCancelled, sources.contains(.tencent) else { return }
                    tcFetched = Date()
                    var batch: [(String, Quote)] = []
                    for symbol in symbols where tracked.contains(symbol) {
                        tcSnapshots[symbol] = snapshots[symbol]
                        if let quote = resolved(symbol) { batch.append((symbol, quote)) }
                    }
                    publish(batch)
                    tencentState = snapshots.isEmpty ? .offline : .live
                    failures = 0
                    if batch.allSatisfy({ $0.1.session == .closed }) { wait = 30 }
                } catch {
                    guard !Task.isCancelled else { return }
                    tencentState = .offline
                    failures += 1
                    wait = min(60, 2 * pow(2, Double(min(failures, 5))))
                }
            }
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    /// Snapshots by TradingView id: quotes 60 codes a call, then, outside US regular hours, each US
    /// stock's pre-market, after-hours or overnight price from its own page.
    private func fetchTencent(_ symbols: [String]) async throws -> [String: PriceSnapshot] {
        var byCode: [String: [(symbol: String, inverted: Bool)]] = [:]
        for symbol in symbols {
            if let (code, inverted) = Tencent.code(for: symbol) { byCode[code, default: []].append((symbol, inverted)) }
        }
        var result: [String: PriceSnapshot] = [:]
        let codes = byCode.keys.sorted()
        for start in stride(from: 0, to: codes.count, by: 60) {
            let url = URL(string: "https://qt.gtimg.cn/q=" + codes[start..<min(start + 60, codes.count)].joined(separator: ","))!
            let (data, response) = try await HTTP.session.data(for: URLRequest(url: url, timeoutInterval: 10))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw MarketError.server("Tencent answered HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            }
            for (code, parsed) in Tencent.snapshots(from: data) {
                for entry in byCode[code] ?? [] {
                    result[entry.symbol] = entry.inverted ? Tencent.inverted(parsed.snapshot) : parsed.snapshot
                    if let chartCode = parsed.chartCode { tcChartCodes[entry.symbol] = chartCode }
                }
            }
        }
        guard extendedHoursEnabled, Tencent.outsideUSRegularHours() else { return result }
        if let last = tcLegsFetched, Date().timeIntervalSince(last) < 20 {
            for symbol in result.keys {
                result[symbol]?.pre = tcSnapshots[symbol]?.pre
                result[symbol]?.post = tcSnapshots[symbol]?.post
                result[symbol]?.overnight = tcSnapshots[symbol]?.overnight
            }
            return result
        }
        tcLegsFetched = Date()
        let pages = result.keys.compactMap { symbol in tcChartCodes[symbol].map { (symbol, $0) } }
        let legs = await withTaskGroup(of: (String, (leg: PriceSnapshot.Leg, session: Quote.Session)?).self) { group in
            for (symbol, chartCode) in pages {
                group.addTask {
                    let url = URL(string: "https://web.ifzq.gtimg.cn/appstock/app/UsMinute/query?code=\(chartCode)")!
                    let data = try? await HTTP.session.data(for: URLRequest(url: url, timeoutInterval: 10)).0
                    return (symbol, data.flatMap(Tencent.extendedLeg))
                }
            }
            var found: [(String, (leg: PriceSnapshot.Leg, session: Quote.Session)?)] = []
            for await item in group { found.append(item) }
            return found
        }
        for case let (symbol, (leg, session)?) in legs {
            switch session {
            case .pre: result[symbol]?.pre = leg
            case .post: result[symbol]?.post = leg
            default: result[symbol]?.overnight = leg
            }
        }
        return result
    }

    private func tencentCandles(_ symbol: String, code: String, inverted: Bool, range: ChartRange) async throws -> [Candle] {
        if code.hasPrefix("us"), tcChartCodes[symbol] == nil { _ = try await fetchTencent([symbol]) }
        guard let url = Tencent.chartURL(code: code, chartCode: tcChartCodes[symbol], range: range) else { return [] }
        let (data, _) = try await HTTP.session.data(for: URLRequest(url: url, timeoutInterval: 15))
        let zone = Tencent.zone(for: code)
        var candles = Tencent.candles(from: data, range: range, zone: zone)
        if inverted {
            candles = candles.map { Candle(time: $0.time, open: 1 / $0.open, high: 1 / $0.low, low: 1 / $0.high, close: 1 / $0.close, volume: $0.volume) }
        }
        return History.trim(candles, range: range, symbol: .init(timeZone: zone, aroundTheClock: code.hasPrefix("fx")))
    }

    private func tencentSearch(_ query: String) async throws -> SearchResults {
        var components = URLComponents(string: "https://smartbox.gtimg.cn/s3/")!
        components.queryItems = [.init(name: "v", value: "2"), .init(name: "q", value: query), .init(name: "t", value: "all"), .init(name: "c", value: "1")]
        let (data, _) = try await HTTP.session.data(for: URLRequest(url: components.url!, timeoutInterval: 10))
        return Tencent.results(fromSearch: data)
    }

    // MARK: - Longbridge

    /// Prices US, Hong Kong and A-share stocks from this signed-in Longbridge account; nil goes back
    /// to TradingView's prices alone.
    public func useLongbridge(_ account: LongbridgeAccount?) {
        guard !isPreview, account !== longbridge || account == nil else { return }
        longbridge = account
        lbRefused = []
        restartLongbridge()
        publish(tracked.compactMap { symbol in resolved(symbol).map { (symbol, $0) } })
    }

    private func restartLongbridge() {
        longbridgePoll?.cancel()
        guard let account = longbridge, account.state == .signedIn, sources.contains(.longbridge), !isPreview else {
            longbridgeState = .connecting
            lbSnapshots = [:]
            longbridge?.covered = 0
            return
        }
        longbridgePoll = Task { [weak self] in await self?.pollLongbridge() }
    }

    /// One `/quote/quotes` call per refresh (2 s at the fastest, 30 s while every covered
    /// market is shut), backing off on errors up to a minute.
    private func pollLongbridge() async {
        var failures = 0
        while !Task.isCancelled, let account = longbridge, account.state == .signedIn, sources.contains(.longbridge) {
            var bySymbol: [String: [String]] = [:]
            for id in tracked where !lbRefused.contains(id) && needs(.longbridge, id) {
                if let symbol = Longbridge.symbol(for: id) { bySymbol[symbol, default: []].append(id) }
            }
            var wait = max(2, publishInterval)
            if !bySymbol.isEmpty {
                do {
                    let snapshots = try await fetchLongbridge(Array(bySymbol.keys), account: account)
                    guard !Task.isCancelled, longbridge === account else { return }
                    lbFetched = Date()
                    var batch: [(String, Quote)] = []
                    for (symbol, ids) in bySymbol {
                        for id in ids where tracked.contains(id) {
                            lbSnapshots[id] = snapshots[symbol]
                            if let quote = resolved(id) { batch.append((id, quote)) }
                        }
                    }
                    publish(batch)
                    account.covered = bySymbol.filter { snapshots[$0.key] != nil }.values.reduce(0) { $0 + $1.count }
                    account.problem = nil
                    longbridgeState = .live
                    failures = 0
                    if batch.allSatisfy({ $0.1.session == .closed }) { wait = 30 }
                } catch {
                    guard !Task.isCancelled else { return }
                    if account.state != .signedIn { break }
                    account.problem = LongbridgeAccount.describe(error)
                    longbridgeState = .offline
                    failures += 1
                    wait = min(60, 2 * pow(2, Double(min(failures, 5))))
                }
            }
            try? await Task.sleep(for: .seconds(wait))
        }
        if longbridge === nil || longbridge?.state != .signedIn { useLongbridge(nil) }
    }

    /// Batches of 500. A refused batch is tried symbol by symbol once, so one bad symbol
    /// (the REST gateway answers those with a 500) does not take the others down with it.
    private func fetchLongbridge(_ symbols: [String], account: LongbridgeAccount) async throws -> [String: PriceSnapshot] {
        var result: [String: PriceSnapshot] = [:]
        for start in stride(from: 0, to: symbols.count, by: Longbridge.batchLimit) {
            let batch = Array(symbols[start..<min(start + Longbridge.batchLimit, symbols.count)])
            do {
                result.merge(try await account.quotes(batch)) { $1 }
            } catch AccountError.server where batch.count > 1 {
                // Only when some symbols go through are the others to blame; if none does, the gateway is.
                var refused: [String] = [], lastError: Error?
                for symbol in batch {
                    do { result.merge(try await account.quotes([symbol])) { $1 } } catch { refused.append(symbol); lastError = error }
                }
                if let lastError, refused.count == batch.count { throw lastError }
                lbRefused.formUnion(tracked.filter { id in refused.contains { Longbridge.symbol(for: id) == $0 } })
            }
        }
        return result
    }

    // MARK: - Preview

    private func previewCandles(for symbol: String, range: ChartRange, extendedHours: Bool) -> [Candle] {
        let count = 120, last = quotes[symbol]?.display(extendedHours: extendedHours).price ?? 100
        var generator = SystemRandomNumberGenerator()
        var closes = [last]
        closes.reserveCapacity(count)
        for _ in 1..<count { closes.append(closes.last! * (1 + Double.random(in: -0.012...0.011, using: &generator))) }
        let step: TimeInterval = [.hour: 30, .fourHours: 120, .day: 720, .week: 5040, .month: 21_600, .quarter: 64_800, .year: 262_800, .all: 1_314_000][range]!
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
