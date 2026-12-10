import Foundation
import Testing
@testable import KobanCore

@Test func longbridgeSymbolsCoverUSHongKongAndAShares() {
    #expect(Longbridge.symbol(for: "NASDAQ:AAPL") == "AAPL.US")
    #expect(Longbridge.symbol(for: "NYSE:BRK.B") == "BRK.B.US")
    #expect(Longbridge.symbol(for: "AMEX:SPY") == "SPY.US")
    #expect(Longbridge.symbol(for: "HKEX:700") == "700.HK")
    #expect(Longbridge.symbol(for: "SSE:600519") == "600519.SH")
    #expect(Longbridge.symbol(for: "SZSE:000001") == "000001.SZ")
    for other in ["TSE:7203", "BINANCE:BTCUSDT", "FX_IDC:USDJPY", "TVC:GOLD", "BOATS:AAPL", "NASDAQ:", "AAPL"] {
        #expect(Longbridge.symbol(for: other) == nil, "\(other)")
    }
}

/// The response example from Longbridge's quote docs, plus a camelCase / string-number variant.
@Test func longbridgeSnapshotsReadProtoJSON() throws {
    let docs = #"{"code":0,"message":"","data":{"secu_quote":[{"symbol":"700.HK","last_done":"338.000","prev_close":"334.800","open":"340.600","high":"340.600","low":"333.000","timestamp":1651115955,"volume":7310881,"turnover":"2461463161.000"},{"symbol":"AAPL.US","last_done":"156.570","prev_close":"156.800","open":"155.910","high":"159.790","low":"155.380","timestamp":1651089600,"volume":88063191,"turnover":"13865092584.000","pre_market_quote":{"last_done":"155.880","timestamp":1651066201,"volume":1575504,"turnover":"246653442.000","high":"158.400","low":"155.100","prev_close":"156.800"},"post_market_quote":{"last_done":"158.770","timestamp":1651103995,"volume":6188441,"turnover":"970874184.759","high":"159.400","low":"156.400","prev_close":"156.570"}}]}}"#
    let snapshots = try Longbridge.snapshots(from: Data(docs.utf8))
    let tencent = try #require(snapshots["700.HK"])
    #expect(tencent.price == 338 && tencent.previousClose == 334.8 && tencent.time == 1_651_115_955 && tencent.priceScale == 1000)
    #expect(tencent.pre == nil && tencent.post == nil && tencent.overnight == nil)
    let apple = try #require(snapshots["AAPL.US"])
    #expect(apple.pre == .init(price: 155.88, time: 1_651_066_201) && apple.post == .init(price: 158.77, time: 1_651_103_995))

    let camel = #"{"code":"0","data":{"secuQuote":[{"symbol":"NVDA.US","lastDone":"132.5","prevClose":"129.86","timestamp":"1796890318","overNightQuote":{"lastDone":"133.43","timestamp":"1796890318"},"preMarketQuote":{"lastDone":"0","timestamp":"0"}},{"symbol":"X.US","last_done":""}]}}"#
    let nvda = try #require(try Longbridge.snapshots(from: Data(camel.utf8))["NVDA.US"])
    #expect(nvda.price == 132.5 && nvda.time == 1_796_890_318 && nvda.overnight?.price == 133.43 && nvda.pre == nil && nvda.priceScale == 100)

    #expect(throws: AccountError.self) {
        try Longbridge.snapshots(from: Data(#"{"code":301600,"message":"invalid symbol","data":null}"#.utf8))
    }
}

@Test func longbridgeMergeKeepsTheNewerPriceAndTheSessionsLeg() throws {
    let regularClose = 1_796_864_400.0 // 2026-12-09 16:00 ET
    let tv = Quote(price: 352.0, change: -2.05, changePercent: -0.58, previousClose: 354.05,
                   session: .post, delay: 0, priceScale: 100, time: Date(timeIntervalSince1970: regularClose - 60))
    var lb = PriceSnapshot(price: 352.27, previousClose: 354.05, open: 353.56, high: 355, low: 351, time: regularClose,
                                 priceScale: 1000, pre: .init(price: 353.1, time: regularClose - 30_000),
                                 post: .init(price: 351.5, time: regularClose + 1800), overnight: nil)

    // Longbridge is newer: its regular price, TradingView's session and scale, and the after-hours leg.
    let post = lb.quote(base: tv, session: tv.session, symbol: "NASDAQ:AAPL", allowNight: true)
    #expect(post.price == 352.27 && post.priceScale == 100 && post.session == .post && post.delay == 0)
    #expect(abs(post.change - (352.27 - 354.05)) < 1e-9)
    let ext = try #require(post.extended)
    #expect(ext.session == .post && ext.price == 351.5 && abs(ext.change - (351.5 - 352.27)) < 1e-9)

    // A stale leg (yesterday's pre-market) never shows, whatever the session says.
    var pre = tv
    pre.session = .pre
    #expect(lb.quote(base: pre, session: pre.session, symbol: "NASDAQ:AAPL", allowNight: true).extended == nil)

    // The source the user put first is used as it is, even when TradingView ticked later.
    var fresher = tv
    fresher.time = Date(timeIntervalSince1970: regularClose + 60)
    fresher.price = 352.4
    #expect(lb.quote(base: fresher, session: fresher.session, symbol: "NASDAQ:AAPL", allowNight: true).price == 352.27)

    // Overnight: only with night prices allowed, and then the quote reads as overnight.
    var closed = tv
    closed.session = .closed
    lb.overnight = .init(price: 347.73, time: regularClose + 25_000)
    let night = lb.quote(base: closed, session: closed.session, symbol: "NASDAQ:AAPL", allowNight: true)
    #expect(night.session == .overnight && night.extended?.price == 347.73 && night.extended?.session == .overnight)
    let nightOff = lb.quote(base: closed, session: closed.session, symbol: "NASDAQ:AAPL", allowNight: false)
    #expect(nightOff.session == .closed && nightOff.extended == nil)
}

/// Real timestamps from 2026-12-10 03:11 ET: TradingView's `lp_time` sits at 19:59:55 ET, after Longbridge's
/// 16:00 close; Longbridge's overnight leg still counts as newer than its own regular price.
@Test func longbridgeOvernightLegMergesOverALaterTradingViewClose() throws {
    let tv = Quote(price: 352.27, change: -1.78, changePercent: -0.5, previousClose: 354.05, session: .closed,
                   time: Date(timeIntervalSince1970: 1_796_864_395))
    let lb = PriceSnapshot(price: 352.27, previousClose: 354.05, time: 1_796_850_000, priceScale: 1000,
                                 overnight: .init(price: 347.85, time: 1_796_890_318))
    let quote = lb.quote(base: tv, session: tv.session, symbol: "NASDAQ:AAPL", allowNight: true)
    #expect(quote.time == Date(timeIntervalSince1970: 1_796_850_000) && quote.session == .overnight)
    let ext = try #require(quote.extended)
    #expect(ext.price == 347.85 && abs(ext.change - (347.85 - 352.27)) < 1e-9)
}

@Test func sourcesPickTheFirstLivePriceInOrder() {
    let first = Quote(price: 1, change: 0, changePercent: 0), second = Quote(price: 2, change: 0, changePercent: 0)
    #expect(DataSource.pick([.init(quote: first, live: false), .init(quote: second, live: true)])?.price == 2)
    #expect(DataSource.pick([.init(quote: nil, live: false), .init(quote: first, live: false), .init(quote: second, live: false)])?.price == 1)
    #expect(DataSource.pick([.init(quote: nil, live: true)]) == nil)
}

@Test func longbridgeCandlesReadProtoJSON() throws {
    let json = #"{"code":0,"data":{"symbol":"700.HK","candlesticks":[{"close":"349.400","open":"346.000","low":"344.400","high":"354.000","volume":"14874352","turnover":"5211396745.590","timestamp":"1796889600","trade_session":0},{"close":"347.600","open":"350.000","low":"346.200","high":"351.000","volume":12000000,"timestamp":1796803200}]}}"#
    let bars = try Longbridge.candles(from: Data(json.utf8))
    #expect(bars.count == 2 && bars[0].time == Date(timeIntervalSince1970: 1_796_803_200) && bars[1].close == 349.4 && bars[1].high == 354)
    #expect(Longbridge.candlePlan(.day) == (5, 300) && Longbridge.candlePlan(.all) == (3000, 600))
}
