import Foundation
import Testing
@testable import KobanCore

/// Talks to TradingView for real. Off by default; run it with
///
///     KOBAN_LIVE=1 swift test --filter LiveSmoke
///
/// It fails (and `swift test` exits non-zero) when the feed, history, search or
/// symbol lookup stop working, or a currency in `Currency.all` loses its quote.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KOBAN_LIVE"] == "1"))
@MainActor
struct LiveSmoke {
    let market = Market()

    private func waitFor(_ seconds: Double, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
    }

    @Test func quotesHistorySearchAndLookup() async throws {
        let samples = ["FX_IDC:USDJPY", "BINANCE:BTCUSDT", "NASDAQ:AAPL", "TSE:7203", "SSE:600519", "COMEX:GC1!"]
        let currencies = Set(Currency.all.compactMap(\.usdSymbol))
        market.track(Set(samples).union(currencies))
        try await waitFor(20) { market.connection == .live && market.quotes.count == samples.count + currencies.count }
        #expect(market.connection == .live)
        for symbol in samples {
            let quote = try #require(market.quotes[symbol], "no quote for \(symbol)")
            let extSummary = quote.extended.map { " ext=\(PriceText.string($0.price, scale: quote.priceScale)) (\($0.session))" } ?? ""
            print("quote \(symbol): \(PriceText.string(quote.price, scale: quote.priceScale)) \(PriceText.percent(quote.changePercent)) session=\(quote.session) delay=\(quote.delay)s\(extSummary)")
        }
        let extendedDay = try await market.candles(for: "NASDAQ:AAPL", range: .day, extendedHours: true)
        print("candles NASDAQ:AAPL day(extended): \(extendedDay.count) bars")
        #expect(extendedDay.count >= 2)
        let missing = currencies.subtracting(market.quotes.keys).sorted()
        #expect(missing.isEmpty, "currencies without a quote: \(missing)")
        print("currencies: \(currencies.count - missing.count)/\(currencies.count) quoted")

        // Coalescing: BTC streams several ticks a second, `quotes` may change once.
        var changes = 0, last = market.quotes
        let start = Date()
        while Date().timeIntervalSince(start) < 5 {
            try await Task.sleep(for: .milliseconds(20))
            if market.quotes != last { changes += 1; last = market.quotes }
        }
        print("quotes published \(changes) times in 5 s")
        #expect(changes <= 6)

        // History: every range for an FX pair, a coin and a stock, all at once.
        let charted = ["FX_IDC:USDJPY", "BINANCE:BTCUSDT", "NASDAQ:AAPL"]
        var requests: [(String, ChartRange, Task<[Candle], Error>)] = []
        for symbol in charted {
            for range in ChartRange.allCases {
                requests.append((symbol, range, Task { try await market.candles(for: symbol, range: range) }))
            }
        }
        let format = Date.ISO8601FormatStyle(timeSeparator: .colon).year().month().day().time(includingFractionalSeconds: false)
        for (symbol, range, request) in requests {
            let candles = try await request.value
            print("candles \(symbol) \(range): \(candles.count) bars, \(candles.first.map { $0.time.formatted(format) } ?? "-") → \(candles.last.map { $0.time.formatted(format) } ?? "-")")
            #expect(candles.count >= 2, "\(symbol) \(range) returned \(candles.count) bars")
        }
        let cachedStart = Date()
        _ = try await market.candles(for: "NASDAQ:AAPL", range: .year)
        #expect(Date().timeIntervalSince(cachedStart) < 0.05, "second request should come from the cache")
        await #expect(throws: MarketError.self) { try await market.candles(for: "FOO:NOSUCHTHING", range: .day) }

        let moutai = try await market.search("茅台")
        print("search 茅台: \(moutai.prefix(3).map { "\($0.id) \($0.name) [\($0.kind)]" })")
        #expect(moutai.contains { $0.id == "SSE:600519" })
        let gold = try await market.search("gold futures")
        print("search gold futures: \(gold.prefix(3).map { "\($0.id) \($0.name) [\($0.kind)] logos=\($0.logos)" })")
        #expect(!gold.isEmpty)

        let resolved = await market.resolve(["TSE:7203", "FOO:NOSUCHTHING", "BINANCE:BTCUSDT", "HKEX:700", "TSE:7203"])
        for asset in resolved { print("resolve \(asset.id): \(asset.name) [\(asset.kind)] \(asset.currency) logos=\(asset.logos)") }
        #expect(resolved.map(\.id) == ["TSE:7203", "BINANCE:BTCUSDT", "HKEX:700"])
    }

    @Test func socketSetsUpAgainAfterReconnecting() async throws {
        let socket = Socket()
        var states: [Market.Connection] = [], opens = 0, snapshots = 0
        socket.onState = { states.append($0) }
        socket.onOpen = { [unowned socket] in
            opens += 1
            socket.send("quote_create_session", ["qs_t"])
            socket.send("quote_set_fields", ["qs_t", "lp"])
            socket.send("quote_add_symbols", ["qs_t", "BINANCE:BTCUSDT"])
        }
        socket.onMessage = { method, _ in if method == "qsd" { snapshots += 1 } }
        socket.start()
        try await waitFor(15) { snapshots > 0 }
        let before = snapshots
        socket.reconnect()
        try await waitFor(15) { snapshots > before && states.last == .live }
        print("socket states: \(states), opens: \(opens)")
        #expect(opens == 2)
        #expect(states == [.connecting, .live, .connecting, .live])
    }

    /// The sign-in up to the point where a browser would open: discovery,
    /// loopback port, client registration and the consent URL. Registers one
    /// throwaway public client at TradingView per run.
    @Test func accountSignInReachesTheConsentPage() async throws {
        let account = TradingViewAccount(defaults: UserDefaults(suiteName: "koban-live-\(UUID().uuidString)")!)
        let attempt = try await account.prepareSignIn()
        print("authorize: \(attempt.url.absoluteString)")
        #expect(attempt.redirect.hasPrefix("http://127.0.0.1:") && attempt.redirect.hasSuffix("/callback"))
        #expect(!attempt.clientID.isEmpty)
        let query = URLComponents(url: attempt.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains { $0.name == "redirect_uri" && $0.value == attempt.redirect })
        #expect(query.contains { $0.name == "resource" && $0.value == "https://mcp.tradingview.com/mcp" })

        // TradingView accepts the client and passes the request on to its sign-in
        // page; an unknown client gets a 400 "Authorization request rejected" instead.
        let (_, response) = try await URLSession.shared.data(from: attempt.url)
        print("authorize redirects to: \(response.url?.absoluteString.prefix(90) ?? "")…")
        #expect(response.url?.path.hasPrefix("/accounts/signin") == true)

        // The browser's return trip, with a forged state, is caught and rejected.
        let port = try #require(URLComponents(string: attempt.redirect)?.port)
        async let target = attempt.callback.callback(timeout: 10)
        _ = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/callback?code=c&state=forged")!)
        let returned = try await target
        #expect(throws: AccountError.server("state mismatch")) { try OAuth.code(fromCallback: returned, state: attempt.state) }
    }
}
