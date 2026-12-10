import Foundation
import Testing
@testable import KobanCore

@Test func tencentCodesFollowTradingViewIds() {
    #expect(Tencent.code(for: "NASDAQ:AAPL")! == ("usAAPL", false))
    #expect(Tencent.code(for: "NYSE:BRK.B")! == ("usBRK.B", false))
    #expect(Tencent.code(for: "HKEX:700")! == ("hk00700", false))
    #expect(Tencent.code(for: "SSE:600519")! == ("sh600519", false))
    #expect(Tencent.code(for: "SZSE:000001")! == ("sz000001", false))
    #expect(Tencent.code(for: "TSE:7203")! == ("jp7203", false))
    #expect(Tencent.code(for: "FX_IDC:USDJPY")! == ("fxUSDJPY", false))
    #expect(Tencent.code(for: "FX_IDC:CNYJPY")! == ("fxCNYJPY", false))
    #expect(Tencent.code(for: "FX_IDC:USDEUR")! == ("fxEURUSD", true))
    #expect(Tencent.code(for: "TVC:GOLD")! == ("hf_XAU", false))
    for none in ["BINANCE:BTCUSDT", "CRYPTO:BTCUSD", "HKEX:ABC", "FX_IDC:USD", "NASDAQ:"] {
        #expect(Tencent.code(for: none) == nil, "\(none)")
    }
}

/// Lines captured 2026-12-10 ~17:10 JST; times checked with `date -j`.
@Test func tencentQuotesParseEachMarketInItsOwnTimeZone() throws {
    let text = """
    v_usAAPL="200~苹果~AAPL.OQ~352.27~354.05~353.56~31715296~0~0~348.88~40~0~0~0~0~0~0~0~0~349.05~200~0~0~0~0~0~0~0~0~~2026-12-09 16:00:01~-1.78~-0.50~353.85~348.14~USD~31715296";
    v_hk00700="100~腾讯控股~00700~349.400~347.600~346.000~14874352.0~0~0~349.400~0~0~0~0~0~0~0~0~0~349.400~0~0~0~0~0~0~0~0~0~14874352.0~2026/12/10 16:08:39~1.800~0.52~354.000~344.400~349.400";
    v_sh600519="1~贵州茅台~600519~1525.52~1523.00~1520.00~28976~14133~14843~1525.52~3~1525.50~18~1525.49~1~1525.48~2~1525.41~1~1525.60~2~1525.99~1~1526.00~11~1526.11~5~1526.29~4~~20261210161451~2.52~0.17~1533.00~1510.80~1525.52/28976/4424914467";
    v_jp7203="351~Toyota Motor Corp.~7203.T~3373~3368~3342~13770600~~~~~~~~~~~~~~~~~~~~~~~~2026-12-10 14:30:00~5~0.14846~3389~3342~~13770600";
    v_fxUSDJPY="310~美元日元~USDJPY~161.1200~0~20261210170732~161.0100~161.0300~161.2200~160.7300~161.1400~161.1500~0.1100~0.07";
    v_hf_XAU="3767.67,-1.69,3767.67,3768.02,3842.70,3754.28,17:07:00,3832.58,3834.67,0,0,0,2026-12-10,伦敦金（现货黄金）";
    v_pv_none_match="1";
    v_usZERO="200~x~ZERO.N~0~1~1~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~0~~2026-12-09 16:00:01~0~0~0~0~USD";
    """
    let data = try #require(text.data(using: Tencent.gbk))
    let now = Date(timeIntervalSince1970: 1_796_894_000)
    let quotes = Tencent.snapshots(from: data, now: now)
    #expect(Set(quotes.keys) == ["usAAPL", "hk00700", "sh600519", "jp7203", "fxUSDJPY", "hf_XAU"])
    let apple = try #require(quotes["usAAPL"])
    #expect(apple.snapshot.price == 352.27 && apple.snapshot.previousClose == 354.05 && apple.snapshot.time == 1_796_850_001)
    #expect(apple.snapshot.high == 353.85 && apple.snapshot.low == 348.14 && apple.chartCode == "usAAPL.OQ")
    #expect(quotes["hk00700"]?.snapshot.time == 1_796_890_119 && quotes["hk00700"]?.snapshot.priceScale == 1000 && quotes["hk00700"]?.chartCode == nil)
    #expect(quotes["sh600519"]?.snapshot.time == 1_796_890_491)
    #expect(quotes["jp7203"]?.snapshot.time == 1_796_884_200)
    let yen = try #require(quotes["fxUSDJPY"]?.snapshot)
    #expect(yen.price == 161.12 && yen.previousClose == 161.01 && yen.high == 161.22 && yen.low == 160.73 && yen.time == 1_796_893_652)
    let gold = try #require(quotes["hf_XAU"]?.snapshot)
    #expect(gold.price == 3767.67 && gold.previousClose == 3832.58 && gold.high == 3842.70 && gold.time == 1_796_893_620)

    // A time ahead of now (a futures line read across midnight) is dropped.
    #expect(Tencent.snapshots(from: data, now: Date(timeIntervalSince1970: 1_796_890_000))["hf_XAU"] == nil)

    let euro = Tencent.inverted(PriceSnapshot(price: 1.25, previousClose: 1.0, high: 1.3, low: 1.2, time: 0, priceScale: 10_000))
    #expect(euro.price == 0.8 && euro.previousClose == 1 && euro.high == 1 / 1.2 && euro.low == 1 / 1.3)
}

@Test func tencentExtendedChartsAndSearch() throws {
    let pan = #"{"code":0,"data":{"usAAPL.OQ":{"pandata":{"last":"348.19","volume":"176950","pct":"-1.16","netchange":"-4.08","time":"2026-12-10 04:13:47","tag":"before","season":"EST"}}}}"#
    let (leg, session) = try #require(Tencent.extendedLeg(from: Data(pan.utf8)))
    #expect(leg == .init(price: 348.19, time: 1_796_894_027) && session == .pre)

    let ny = TimeZone(identifier: "America/New_York")!, hk = TimeZone(identifier: "Asia/Hong_Kong")!
    let minutes = #"{"data":{"hk00700":{"data":{"date":"20261210","data":["0930 346.000 722403 250194482.800","0931 347.800 928232 321423596.800","0932 349.000 1021412 353873434.900","1559 350.800 13010652 4560157455.590","1608 349.400 14874352 5211396745.590"]}}}}"#
    let hour = Tencent.candles(from: Data(minutes.utf8), range: .hour, zone: hk)
    #expect(hour.count == 5 && hour.first?.time == Date(timeIntervalSince1970: 1_796_866_200) && hour.last?.close == 349.4)
    let day = Tencent.candles(from: Data(minutes.utf8), range: .day, zone: hk)
    #expect(day.count == 3 && day[0].open == 346 && day[0].high == 349 && day[0].close == 349)

    let kline = #"{"code":0,"data":{"usAAPL.OQ":{"day":[["2026-12-08","350.630","354.050","354.700","348.160","38083153.000"],["2026-12-09","353.560","352.270","353.850","348.140","31715296.000"]]}}}"#
    let bars = Tencent.candles(from: Data(kline.utf8), range: .year, zone: ny)
    #expect(bars.count == 2 && bars[1].open == 353.56 && bars[1].close == 352.27 && bars[1].high == 353.85 && bars[1].low == 348.14)

    #expect(Tencent.chartURL(code: "usAAPL", chartCode: nil, range: .day) == nil)
    #expect(Tencent.chartURL(code: "usAAPL", chartCode: "usAAPL.OQ", range: .week)?.absoluteString.contains("dayus/query?code=usAAPL.OQ") == true)
    #expect(Tencent.chartURL(code: "jp7203", chartCode: nil, range: .day) == nil)
    #expect(Tencent.chartURL(code: "fxUSDJPY", chartCode: nil, range: .year) == nil)

    let search = #"v_hint="hk~00700~腾讯控股~tencent~GP^us~tcehy.ps~Tencent~tencent~GP^us~brk.b.n~Berkshire~brk~GP^sh~600519~贵州茅台~gzmt~GP-A^jj~000001~x~x~JJ""#
    let assets = Tencent.results(fromSearch: Data(search.utf8)).assets
    #expect(assets.map(\.id) == ["HKEX:700", "OTC:TCEHY", "NYSE:BRK.B", "SSE:600519"])
    #expect(assets[0].name == "腾讯控股" && assets[0].currency == "HKD" && assets[3].kind == .stock)
}

@Test func marketHoursReadEachMarketsClock() {
    let preMarket = Date(timeIntervalSince1970: 1_796_895_000) // Thu 2026-12-10 04:30 ET
    var apple = PriceSnapshot(price: 352.27, previousClose: 354.05, time: 1_796_850_001, priceScale: 100)
    #expect(MarketHours.session("NASDAQ:AAPL", apple, now: preMarket) == .closed)
    apple.pre = .init(price: 348.19, time: 1_796_894_027)
    #expect(MarketHours.session("NASDAQ:AAPL", apple, now: preMarket) == .pre)
    let quote = apple.quote(base: nil, session: nil, symbol: "NASDAQ:AAPL", allowNight: true, now: preMarket)
    #expect(quote.session == .pre && quote.extended?.price == 348.19 && abs(quote.change - (352.27 - 354.05)) < 1e-9)

    let tencent = PriceSnapshot(price: 349.4, time: 1_796_869_700, priceScale: 1000) // traded 10:28 HKT
    #expect(MarketHours.session("HKEX:700", tencent, now: Date(timeIntervalSince1970: 1_796_869_800)) == .regular)
    #expect(MarketHours.session("HKEX:700", tencent, now: Date(timeIntervalSince1970: 1_796_877_000)) == .regular) // lunch
    #expect(MarketHours.session("HKEX:700", tencent, now: Date(timeIntervalSince1970: 1_796_869_800 + 86_400)) == .closed) // stale: a holiday
    let saturday = Date(timeIntervalSince1970: 1_797_094_800)
    #expect(MarketHours.session("FX_IDC:USDJPY", tencent, now: saturday) == .closed)
    #expect(MarketHours.session("FX_IDC:USDJPY", tencent, now: preMarket) == .regular)
}

@Test func aSlowerSourceKeepsTradingViewsDelay() {
    let tv = Quote(price: 349.0, change: 1.4, changePercent: 0.4, previousClose: 347.6, delay: 900,
                   time: Date(timeIntervalSince1970: 1_796_869_000))
    let close = PriceSnapshot(price: 349.4, previousClose: 347.6, time: 1_796_869_000 + 120, priceScale: 1000)
    #expect(close.quote(base: tv, session: .regular, symbol: "HKEX:700", allowNight: true).delay == 900)
    let live = PriceSnapshot(price: 349.4, previousClose: 347.6, time: 1_796_869_000 + 800, priceScale: 1000)
    let quote = live.quote(base: tv, session: .regular, symbol: "HKEX:700", allowNight: true)
    #expect(quote.delay == 0 && quote.price == 349.4 && quote.priceScale == 100)
}

@Test func searchMergesSourcesAndFoldsWarrants() throws {
    let tv = try Search.results(from: Data("""
    {"symbols": [
      {"symbol": "1810", "description": "Xiaomi Corporation Class B", "type": "stock", "exchange": "HKEX", "logoid": "xiaomi"},
      {"symbol": "11259", "description": "BNP Paribas Warrant", "type": "warrant", "exchange": "HKEX"}
    ]}
    """.utf8))
    #expect(tv.assets.map(\.id) == ["HKEX:1810"] && tv.derivatives.map(\.id) == ["HKEX:11259"])
    let tc = Tencent.results(fromSearch: Data(#"v_hint="hk~01810~小米集团w~xmjtw~GP^us~xiacy.ps~小米集团(adr)~xmjtadr~GP^hk~13011~小米信证七二沽A~x~QZ""#.utf8))
    #expect(tc.assets.map(\.name) == ["小米集团W", "小米集团(ADR)"] && tc.derivatives.map(\.id) == ["HKEX:13011"])

    let merged = Search.merge([tv, tc], chineseNames: true)
    #expect(merged.assets.map(\.id) == ["HKEX:1810", "OTC:XIACY"])
    #expect(merged.assets[0].name == "小米集团W" && merged.assets[0].logos == ["xiaomi"])
    #expect(merged.derivatives.map(\.id) == ["HKEX:11259", "HKEX:13011"])
    // Tencent first keeps its order and name but borrows TradingView's logo.
    let tencentFirst = Search.merge([tc, tv], chineseNames: true)
    #expect(tencentFirst.assets[0].logos == ["xiaomi"])
    #expect(Search.merge([tv, tc], chineseNames: false).assets[0].name == "Xiaomi Corporation Class B")
}
