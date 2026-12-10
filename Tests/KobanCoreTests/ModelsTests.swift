import Foundation
import Testing
@testable import KobanCore

@Test func labelsReadLikeTheMenuBar() {
    #expect(Asset.defaults[0].label == "BTC")
    #expect(Asset.defaults[2].label == "USD/JPY")
    #expect(Asset.defaults[4].label == "AAPL")
}

@Test func compactPricesKeepFiveDigits() {
    #expect(PriceText.string(47_909.12, scale: 100, compact: true).filter(\.isNumber) == "47909")
    #expect(PriceText.string(160.364, scale: 1000, compact: true).filter(\.isNumber) == "16036")
    #expect(PriceText.string(6.6722, scale: 10_000).filter(\.isNumber) == "66722")
    #expect(PriceText.string(3419, scale: 1).filter(\.isNumber) == "3419")
}

@Test func converterCrossesThroughTheDollar() {
    let quotes: [String: Quote] = [
        "FX_IDC:USDJPY": Quote(price: 160, change: 0, changePercent: 0),
        "FX_IDC:USDCNY": Quote(price: 6.4, change: 0, changePercent: 0),
        "CRYPTO:BTCUSD": Quote(price: 48_000, change: 0, changePercent: 0),
    ]
    let jpy = Currency.named("JPY")!, cny = Currency.named("CNY")!, btc = Currency.named("BTC")!, usd = Currency.named("USD")!
    #expect(Converter.convert(100, from: usd, to: jpy, quotes: quotes) == 16_000)
    #expect(Converter.convert(64, from: cny, to: jpy, quotes: quotes)! .rounded() == 1_600)
    #expect(Converter.convert(1, from: btc, to: jpy, quotes: quotes) == 7_680_000)
    #expect(Converter.convert(1, from: btc, to: Currency.named("ETH")!, quotes: quotes) == nil)
}

@Test func smartPrecisionDropsDecimalsThatCarryNothing() {
    #expect(PriceText.string(3_772.19, scale: 1000, smart: true).filter(\.isNumber) == "377219")
    #expect(PriceText.string(3_772.19, scale: 1000).filter(\.isNumber) == "3772190")
    #expect(PriceText.string(160.364, scale: 1000, smart: true).filter(\.isNumber) == "160364")
    #expect(PriceText.string(1.08345, scale: 100_000, smart: true).filter(\.isNumber) == "108345")
    // Width depends on magnitude only, so a trailing zero still shows.
    #expect(PriceText.string(160.3, scale: 1000, smart: true).filter(\.isNumber) == "160300")
    #expect(PriceText.decimals(47_909.12, scale: 100, smart: true) == 2)
    #expect(PriceText.decimals(3_772.19, scale: 1000, compact: true, smart: true) == 1)
}

@Test func pairsReadAsCurrencyNamesAndFeedTheConverter() {
    let usdjpy = Asset.defaults[2], btc = Asset.defaults[0], aapl = Asset.defaults[4]
    #expect(usdjpy.displayName.contains(" / "))
    #expect(usdjpy.displayName != usdjpy.name || usdjpy.name.contains("/"))
    #expect(aapl.displayName == "Apple Inc.")
    #expect(usdjpy.currencyPair?.base == "USD" && usdjpy.currencyPair?.quote == "JPY")
    #expect(btc.currencyPair?.base == "BTC" && btc.currencyPair?.quote == "USD")
    #expect(aapl.currencyPair == nil)
}

@MainActor @Test func preferencesPersistAndCapTheConverter() throws {
    let suite = "koban.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = Preferences(defaults: defaults)
    #expect(first.refreshSeconds == 1 && first.precision == .smart && first.layout == .row && first.showsExtendedHours == true)
    first.layout = .twoLine
    first.refreshSeconds = 15
    first.chartStyle = .candles
    first.showsExtendedHours = false
    first.converter = ["USD", "JPY", "CNY", "EUR", "GBP"]
    #expect(first.chartRanges == Preferences.defaultChartRanges && !first.chartRanges.contains(.all))
    first.defaultRange = .hour
    first.chartRanges = [.day, .all]
    #expect(first.defaultRange == .day)
    first.chartRanges = []
    #expect(first.chartRanges == [.day, .all])
    #expect(first.activeSources == [.tradingView] && first.sourceOrder == DataSource.allCases)
    first.enabledSources = []
    #expect(first.enabledSources == [.tradingView])
    first.useFirst(.longbridge)
    first.enabledSources.insert(.tencent)
    #expect(first.activeSources == [.longbridge, .tradingView, .tencent])
    #expect(first.proxy == nil && !first.logosViaMirror)
    first.proxy = Proxy(kind: .socks5, host: "127.0.0.1", port: 7890)
    first.logosViaMirror = true
    let second = Preferences(defaults: defaults)
    #expect(second.layout == .twoLine && second.refreshSeconds == 15 && second.chartStyle == .candles && second.showsExtendedHours == false)
    #expect(second.converter == ["USD", "JPY", "CNY", "EUR"])
    #expect(second.chartRanges == [.day, .all] && second.defaultRange == .day)
    #expect(second.proxy == Proxy(kind: .socks5, host: "127.0.0.1", port: 7890) && second.logosViaMirror)
    #expect(second.activeSources == [.longbridge, .tradingView, .tencent])
    #expect(!Proxy(kind: .http, host: " ", port: 7890).isValid && !Proxy(kind: .http, host: "127.0.0.1", port: 70000).isValid)
}

@Test func fastPriceTextMatchesFoundationAcrossEdgeCases() {
    let values: [(Double, Int, Bool, Bool)] = [
        (0, 100, false, true),
        (0.000123, 1_000_000, false, true),
        (1.08345, 100_000, false, true),
        (160.364, 1000, true, true),
        (3_772.19, 1000, false, true),
        (3_772.19, 1000, false, false),
        (47_909.12, 100, true, true),
        (-1_234_567.89, 100, false, true),
        (999.995, 100, false, true),
    ]
    for (v, scale, compact, smart) in values {
        let d = PriceText.decimals(v, scale: scale, compact: compact, smart: smart)
        let expected = v.formatted(.number.precision(.fractionLength(d)))
        let actual = PriceText.string(v, scale: scale, compact: compact, smart: smart)
        #expect(actual == expected, "value=\(v) scale=\(scale) compact=\(compact) smart=\(smart): got \(actual), expected \(expected)")
    }
    // Negative values that round to zero normalize to unsigned zero ("0.00") rather than "-0.00".
    #expect(PriceText.string(-0.0, scale: 100, smart: true) == PriceText.string(0.0, scale: 100, smart: true))
    #expect(PriceText.string(-0.0001, scale: 100, smart: true) == PriceText.string(0.0, scale: 100, smart: true))

    for pct in [-123.45, -10.0, -9.99, -0.001, 0.0, 0.001, 0.05, 1.234, 9.994, 10.0, 42.56] {
        let frac = abs(pct) >= 10 ? 1 : 2
        let expected = (pct / 100).formatted(.percent.precision(.fractionLength(frac)).sign(strategy: .always(includingZero: false)))
        let actual = PriceText.percent(pct)
        #expect(actual == expected, "pct=\(pct): got \(actual), expected \(expected)")
    }
}

@MainActor @Test func preferencesReadsLegacyJSONDataEntries() throws {
    let suite = "koban.tests.legacy.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let enc = JSONEncoder()
    defaults.set(try enc.encode(Preferences.MenuBarLayout.carousel), forKey: "layout")
    defaults.set(try enc.encode(true), forKey: "redUp")
    defaults.set(try enc.encode(15.0), forKey: "refreshSeconds")
    defaults.set(try enc.encode(["USD", "EUR"]), forKey: "converter")

    let loaded = Preferences(defaults: defaults)
    #expect(loaded.layout == .carousel)
    #expect(loaded.redUp == true)
    #expect(loaded.refreshSeconds == 15.0)
    #expect(loaded.converter == ["USD", "EUR"])
}

@Test func logoMirrorProxiesTheTradingViewSVGAsPNG() {
    #expect(Logo.mirrorURL("crypto/XTVCBTC").absoluteString
        == "https://images.weserv.nl/?url=s3-symbol-logo.tradingview.com/crypto/XTVCBTC.svg&output=png&w=96&h=96")
}
