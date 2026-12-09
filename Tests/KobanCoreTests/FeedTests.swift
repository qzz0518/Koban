import Foundation
import Testing
@testable import KobanCore

// MARK: - Framing

@Test func framesCountUTF16NotBytes() {
    let payload = #"{"m":"qsd","p":["qs",{"n":"SSE:600519","v":{"local_description":"贵州茅台"}}]}"#
    let framed = Wire.frame(payload)
    #expect(framed.hasPrefix("~m~\(payload.utf16.count)~m~"))
    #expect(payload.utf16.count != payload.utf8.count)
    #expect(Wire.payloads(in: framed) == [payload])
}

@Test func splitsSeveralMessagesInOneFrame() {
    let first = #"{"m":"qsd","p":["qs",{"n":"TSE:7203","v":{"local_description":"トヨタ自動車"}}]}"#
    let emoji = #"{"m":"x","p":["🪙"]}"#
    let text = Wire.frame(first) + Wire.frame("~h~7") + Wire.frame(emoji)
    let payloads = Wire.payloads(in: text)
    #expect(payloads == [first, "~h~7", emoji])
    #expect(Wire.isHeartbeat(payloads[1]))
    #expect(!Wire.isHeartbeat(payloads[0]))
    #expect(Wire.decode(payloads[0])?.method == "qsd")
}

@Test func stopsAtAMalformedFrame() {
    #expect(Wire.payloads(in: "~m~5~m~hello~m~99~m~short").count == 1)
    #expect(Wire.payloads(in: "garbage").isEmpty)
}

@Test func encodesMethodAndParams() throws {
    let framed = Wire.encode("quote_add_symbols", ["qs", "FX_IDC:USDJPY"])
    let payload = try #require(Wire.payloads(in: framed).first)
    let decoded = try #require(Wire.decode(payload))
    #expect(decoded.method == "quote_add_symbols")
    #expect(decoded.params as? [String] == ["qs", "FX_IDC:USDJPY"])
    #expect(Wire.symbolSpec("COMEX:GC1!").hasPrefix(#"={"#))
}

// MARK: - Quotes and assets

@Test func quotesReadMergedFields() throws {
    var fields: [String: Any] = ["lp": 3419.0, "ch": 12.0, "chp": 0.35, "prev_close_price": 3407.0, "pricescale": 1.0,
                                 "update_mode": "delayed_streaming_1200", "current_session": "out_of_session", "lp_time": 1_796_711_400.0]
    var quote = try #require(Quote(fields: fields))
    #expect(quote.delay == 1200 && quote.session == .closed && quote.priceScale == 1)
    #expect(quote.time == Date(timeIntervalSince1970: 1_796_711_400))
    fields.merge(["lp": 3420.0, "current_session": "market"]) { $1 }
    quote = try #require(Quote(fields: fields))
    #expect(quote.price == 3420 && quote.session == .regular && quote.change == 12)
    #expect(Quote(fields: ["ch": 1.0]) == nil)
    #expect(Wire.delay(updateMode: "streaming") == 0)
    #expect(Wire.session("pre_market") == .pre)
}

@Test func assetsPreferTheUsersLanguage() {
    let fields: [String: Any] = ["short_name": "700", "description": "Tencent Holdings Ltd", "local_description": "騰訊控股",
                                 "language": "zh_TW", "type": "stock", "exchange": "HKEX", "currency_code": "HKD",
                                 "logoid": "tencent", "currency-logoid": "country/HK"]
    let chinese = Wire.asset(symbol: "HKEX:700", fields: fields, language: "zh")
    #expect(chinese.name == "騰訊控股" && chinese.kind == .stock && chinese.logos == ["tencent"])
    #expect(Wire.asset(symbol: "HKEX:700", fields: fields, language: "en").name == "Tencent Holdings Ltd")

    let pair = Wire.asset(symbol: "BINANCE:BTCUSDT", fields: [
        "short_name": "BTCUSDT", "type": "spot", "currency_code": "USDT",
        "base-currency-logoid": "crypto/XTVCBTC", "currency-logoid": "crypto/XTVCUSDT",
    ], language: "en")
    #expect(pair.kind == .crypto && pair.logos == ["crypto/XTVCBTC", "crypto/XTVCUSDT"] && pair.label == "BTC")
}

@Test func kindsMapFromTypeThenTypespecs() {
    #expect(Wire.kind(type: "dr", typespecs: []) == .stock)
    #expect(Wire.kind(type: "swap", typespecs: ["crypto"]) == .crypto)
    #expect(Wire.kind(type: "fund", typespecs: ["etf"]) == .fund)
    #expect(Wire.kind(type: "structured", typespecs: ["etf"]) == .fund)
    #expect(Wire.kind(type: nil, typespecs: ["crypto"]) == .crypto)
    #expect(Wire.kind(type: "bond", typespecs: []) == .other)
}

// MARK: - History

private func bars(from start: Date, every step: TimeInterval, count: Int) -> [Candle] {
    (0..<count).map { Candle(time: start.addingTimeInterval(step * Double($0)), open: 1, high: 1, low: 1, close: 1) }
}

@Test func sessionsThatWrapMidnightTradeAroundTheClock() {
    #expect(History.aroundTheClock(session: "24x7"))
    #expect(History.aroundTheClock(session: "2200-2200"))
    #expect(History.aroundTheClock(session: "1800-1700"))
    #expect(!History.aroundTheClock(session: "0930-1600"))
    #expect(!History.aroundTheClock(session: "0900-1100,1300-1500:23456|0900-1100:7#19890206/0900-1130E0900-1137U1230-1531"))
}

@Test func dayOnA24HourMarketIsTheLast24Hours() {
    // 300 five-minute bars, last one at 2026-12-08 12:35 UTC.
    let last = Date(timeIntervalSince1970: 1_796_733_300)
    let candles = bars(from: last.addingTimeInterval(-299 * 300), every: 300, count: 300)
    let day = History.trim(candles, range: .day, symbol: .init(timeZone: .gmt, aroundTheClock: true))
    #expect(day.count == 288)
    #expect(day.last?.time == last)
}

@Test func dayOnASessionMarketIsTheLastLocalDate() throws {
    // Tokyo: two sessions, 09:00–15:30 JST on Dec 7 and Dec 8 (00:00–06:30 UTC).
    let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
    let dec7 = Date(timeIntervalSince1970: 1_796_601_600) // 2026-12-07 00:00 UTC = 09:00 JST
    let candles = bars(from: dec7, every: 300, count: 79) + bars(from: dec7.addingTimeInterval(86_400), every: 300, count: 79)
    let day = History.trim(candles, range: .day, symbol: .init(timeZone: tokyo, aroundTheClock: false))
    #expect(day.count == 79)
    #expect(day.first?.time == dec7.addingTimeInterval(86_400))
    // Read in the wrong zone, the session straddles midnight (19:00–01:30 New York) and is cut in two.
    let newYork = try #require(TimeZone(identifier: "America/New_York"))
    #expect(History.trim(candles, range: .day, symbol: .init(timeZone: newYork, aroundTheClock: false)).count == 19)
}

@Test func longerRangesCountBackFromTheLastBar() {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let symbol = History.Symbol(timeZone: .gmt, aroundTheClock: true)
    let halfHours = bars(from: start, every: 1800, count: 400)
    #expect(History.trim(halfHours, range: .week, symbol: symbol).count == 336)
    let daily = bars(from: start, every: 86_400, count: 400)
    #expect((365...366).contains(History.trim(daily, range: .year, symbol: symbol).count))
    #expect((89...92).contains(History.trim(daily, range: .quarter, symbol: symbol).count))
    #expect(History.trim(daily, range: .all, symbol: symbol).count == 400)
    #expect(History.trim([], range: .day, symbol: symbol).isEmpty)
    for range in ChartRange.allCases {
        let plan = History.plan(range)
        #expect(plan.count >= 100 && plan.count <= 600)
    }
}

@Test func barsParseFromTimescaleRows() {
    let rows: [[Any]] = [[1_796_733_300.0, 1.0, 2.0, 0.5, 1.5, 10.0], [1_796_733_600.0, 1.5, 2.0, 1.0, 1.8], [1.0, "x", 1.0, 1.0, 1.0]]
    let candles = History.candles(from: rows)
    #expect(candles.count == 2)
    #expect(candles[0].volume == 10 && candles[1].volume == 0 && candles[1].close == 1.8)
}

// MARK: - Search

@Test func searchResultsBecomeAssets() throws {
    let json = """
    {"symbols_remaining": 0, "symbols": [
      {"symbol": "600519", "description": "贵州茅台", "type": "stock", "exchange": "SSE", "source_id": "SSE",
       "currency_code": "CNY", "logoid": "moutai", "currency-logoid": "country/CN", "typespecs": ["common"]},
      {"symbol": "BTCUSD", "description": "Bitcoin / U.S. dollar", "type": "spot", "exchange": "Bitstamp", "prefix": "BITSTAMP",
       "source_id": "BITSTAMP", "currency_code": "USD", "base-currency-logoid": "crypto/XTVCBTC", "currency-logoid": "country/US",
       "typespecs": ["crypto"]},
      {"symbol": "GC", "description": "Gold Futures", "type": "futures", "exchange": "COMEX", "source_id": "COMEX",
       "currency_code": "USD", "logoid": "metal/gold", "contracts": [{"symbol": "GC1!"}, {"symbol": "GC2!"}]},
      {"symbol": "USDJPY", "description": "U.S. DOLLAR / JAPANESE YEN", "type": "forex", "exchange": "ICE", "prefix": "FX_IDC",
       "currency_code": "JPY", "base-currency-logoid": "country/US", "currency-logoid": "country/JP"},
      {"symbol": "USDJPY", "description": "duplicate", "type": "forex", "exchange": "ICE", "prefix": "FX_IDC"},
      {"description": "no symbol"}
    ]}
    """
    let assets = try Search.assets(from: Data(json.utf8))
    #expect(assets.map(\.id) == ["SSE:600519", "BITSTAMP:BTCUSD", "COMEX:GC1!", "FX_IDC:USDJPY"])
    #expect(assets[0].name == "贵州茅台" && assets[0].logos == ["moutai"])
    #expect(assets[1].kind == .crypto && assets[1].exchange == "Bitstamp" && assets[1].logos.count == 2)
    #expect(assets[2].kind == .futures && assets[2].ticker == "GC1!")
    #expect(assets[3].label == "USD/JPY" && assets[3].logos == ["country/US", "country/JP"])
    #expect(throws: MarketError.self) { try Search.assets(from: Data("[]".utf8)) }
}

@Test func searchQueriesKeepPlusAndAmpersand() throws {
    let url = try #require(Search.request("S&P 500+", language: "zh").url?.absoluteString)
    #expect(url.contains("text=S%26P%20500%2B&"))
    #expect(url.contains("lang=zh"))
}

// MARK: - Watchlist import

@Test func watchlistExportsParse() {
    let text = "###Stocks,NASDAQ:AAPL,TSE:7203\r\n###加密\nBINANCE:BTCUSDT, NASDAQ:AAPL ,,\nFX_IDC:USDJPY\n"
    #expect(WatchlistImport.symbols(in: text) == ["NASDAQ:AAPL", "TSE:7203", "BINANCE:BTCUSDT", "FX_IDC:USDJPY"])
    #expect(WatchlistImport.symbols(in: "").isEmpty)
}

// MARK: - Currencies

@Test func everyCurrencyIsUniqueAndNamed() {
    #expect(Set(Currency.all.map(\.code)).count == Currency.all.count)
    for coin in Currency.crypto {
        #expect(coin.name() != coin.code || coin.code == "BNB" || coin.code == "XRP", "\(coin.code) has no name")
    }
    #expect(Currency.named("TON")?.name() == "Toncoin")
    #expect(Currency.named("EUR")?.logo == "country/EU")
}

// MARK: - Typed wire decoder & QuoteState

@Test func typedWireDecoderMergesQuoteDeltasAndHistory() throws {
    let qsd1 = #"{"m":"qsd","p":["qs_koban",{"n":"BINANCE:BTCUSDT","s":"ok","v":{"lp":47909.12,"ch":478.2,"chp":1.01,"prev_close_price":47430.9,"pricescale":100,"update_mode":"delayed_streaming_600","current_session":"pre_market","lp_time":1796711400}}]}"#
    let qsd2 = #"{"m":"qsd","p":["qs_koban",{"n":"BINANCE:BTCUSDT","s":"ok","v":{"lp":48000.0,"current_session":"market"}}]}"#
    let msg1 = try #require(Wire.decodeMessage(qsd1[...], quoteSession: "qs_koban"))
    let msg2 = try #require(Wire.decodeMessage(qsd2[...], quoteSession: "qs_koban"))

    var state = Wire.QuoteState()
    if case .qsd(let s, let sym, let ok, let delta, let asset) = msg1 {
        #expect(s == "qs_koban" && sym == "BINANCE:BTCUSDT" && ok && asset == nil)
        state.apply(delta)
    } else { Issue.record("expected qsd") }

    let q1 = try #require(state.makeQuote())
    #expect(q1.price == 47909.12 && q1.delay == 600 && q1.session == .pre && q1.priceScale == 100)

    if case .qsd(_, _, _, let delta, _) = msg2 {
        state.apply(delta)
    } else { Issue.record("expected qsd") }

    let q2 = try #require(state.makeQuote())
    #expect(q2.price == 48000.0 && q2.session == .regular && q2.delay == 600)

    // Lookup session decodes asset metadata.
    let lookupMsg = #"{"m":"qsd","p":["qs_1",{"n":"HKEX:700","s":"ok","v":{"short_name":"700","description":"Tencent Holdings Ltd","local_description":"騰訊控股","language":"zh_TW","type":"stock","exchange":"HKEX","currency_code":"HKD","logoid":"tencent"}}]}"#
    if case .qsd(_, let sym, _, _, let assetFields) = try #require(Wire.decodeMessage(lookupMsg[...], quoteSession: "qs_koban")),
       let asset = assetFields?.makeAsset(symbol: sym, language: "zh") {
        #expect(asset.name == "騰訊控股" && asset.logos == ["tencent"])
    } else { Issue.record("expected lookup asset") }

    // Timescale update decodes candles directly.
    let tsMsg = #"{"m":"timescale_update","p":["cs_1",{"sds_1":{"s":[{"i":0,"v":[1796733300,1.0,2.0,0.5,1.5,10.0]},{"i":1,"v":[1796733600,1.5,2.0,1.0,1.8]}]}}]}"#
    if case .timescaleUpdate(let sess, let candles) = try #require(Wire.decodeMessage(tsMsg[...], quoteSession: "qs_koban")) {
        #expect(sess == "cs_1" && candles.count == 2 && candles[0].volume == 10.0 && candles[1].close == 1.8)
    } else { Issue.record("expected timescaleUpdate") }
}
