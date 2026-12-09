import Foundation
import Observation

/// Everything the user chose, persisted to `UserDefaults` as it changes.
@MainActor
@Observable
public final class Preferences {
    public enum MenuBarLayout: String, Codable, Sendable, CaseIterable { case row, carousel, twoLine }
    public enum MenuBarColoring: String, Codable, Sendable, CaseIterable { case color, mono }
    public enum ChangeDisplay: String, Codable, Sendable, CaseIterable { case percent, amount }
    public enum Density: String, Codable, Sendable, CaseIterable { case comfortable, compact }
    public enum ChartStyle: String, Codable, Sendable, CaseIterable { case area, candles }
    public enum Appearance: String, Codable, Sendable, CaseIterable { case auto, light, dark }
    public enum Precision: String, Codable, Sendable, CaseIterable { case smart, full }

    /// The converter holds at most this many currencies.
    public static let converterLimit = 4
    /// The publish intervals the 行情 pane offers, in seconds.
    public static let refreshChoices: [Double] = [1, 2, 5, 15, 60]
    public static let chartRefreshChoices: [Double] = [1, 5, 15]

    /// Every asset the user follows, in the order the popover lists them.
    public var watchlist: [Asset] { didSet { saveEncoded(watchlist, "watchlist") } }
    /// Ids of the watchlist assets pinned to the menu bar, in display order.
    public var menuBar: [String] { didSet { save(menuBar, "menuBar") } }
    public var layout: MenuBarLayout { didSet { save(layout, "layout") } }
    public var carouselSeconds: Double { didSet { save(carouselSeconds, "carouselSeconds") } }
    public var showsLogo: Bool { didSet { save(showsLogo, "showsLogo") } }
    public var showsLabel: Bool { didSet { save(showsLabel, "showsLabel") } }
    public var showsChange: Bool { didSet { save(showsChange, "showsChange") } }
    /// East Asian convention: red rises, green falls.
    public var redUp: Bool { didSet { save(redUp, "redUp") } }
    /// Currency codes of the converter cells, left to right.
    public var converter: [String] { didSet { save(converter, "converter") } }
    public var carouselPausesOnHover: Bool { didSet { save(carouselPausesOnHover, "carouselPausesOnHover") } }
    public var menuBarColoring: MenuBarColoring { didSet { save(menuBarColoring, "menuBarColoring") } }
    public var changeDisplay: ChangeDisplay { didSet { save(changeDisplay, "changeDisplay") } }
    public var showsTray: Bool { didSet { save(showsTray, "showsTray") } }
    public var density: Density { didSet { save(density, "density") } }
    public var defaultRange: ChartRange { didSet { save(defaultRange, "defaultRange") } }
    public var chartStyle: ChartStyle { didSet { save(chartStyle, "chartStyle") } }
    public var ambientGlow: Bool { didSet { save(ambientGlow, "ambientGlow") } }
    public var appearance: Appearance { didSet { save(appearance, "appearance") } }
    public var precision: Precision { didSet { save(precision, "precision") } }
    public var showsMascot: Bool { didSet { save(showsMascot, "showsMascot") } }
    /// How often quotes publish to the interface, in seconds.
    public var refreshSeconds: Double { didSet { save(refreshSeconds, "refreshSeconds") } }
    /// How often open sparklines and charts refetch, in minutes.
    public var chartRefreshMinutes: Double { didSet { save(chartRefreshMinutes, "chartRefreshMinutes") } }
    /// 盘前 / 盘后 / 夜盘 / 已收盘 / 延迟 captions.
    public var showsSessionBadges: Bool { didSet { save(showsSessionBadges, "showsSessionBadges") } }
    /// Live pre-market, after-hours and overnight US equity prices and 1-day charts.
    public var showsExtendedHours: Bool { didSet { save(showsExtendedHours, "showsExtendedHours") } }
    /// The amount a fresh converter starts from.
    public var converterAmount: Double { didSet { save(converterAmount, "converterAmount") } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private static let decoder = JSONDecoder()
    @ObservationIgnored private static let encoder = JSONEncoder()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let decoder = Self.decoder
        func load<T: Decodable>(_ key: String, _ fallback: T) -> T {
            defaults.data(forKey: key).flatMap { try? decoder.decode(T.self, from: $0) } ?? fallback
        }
        func loadBool(_ key: String, _ fallback: Bool) -> Bool {
            guard let obj = defaults.object(forKey: key) else { return fallback }
            if let num = obj as? NSNumber { return num.boolValue }
            if let data = obj as? Data, let v = try? decoder.decode(Bool.self, from: data) { return v }
            return fallback
        }
        func loadDouble(_ key: String, _ fallback: Double) -> Double {
            guard let obj = defaults.object(forKey: key) else { return fallback }
            if let num = obj as? NSNumber { return num.doubleValue }
            if let data = obj as? Data, let v = try? decoder.decode(Double.self, from: data) { return v }
            return fallback
        }
        func loadRaw<T: RawRepresentable & Decodable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            guard let obj = defaults.object(forKey: key) else { return fallback }
            if let raw = obj as? String, let v = T(rawValue: raw) { return v }
            if let data = obj as? Data, let v = try? decoder.decode(T.self, from: data) { return v }
            return fallback
        }
        func loadStrings(_ key: String, _ fallback: [String]) -> [String] {
            guard let obj = defaults.object(forKey: key) else { return fallback }
            if let arr = obj as? [String] { return arr }
            if let data = obj as? Data, let v = try? decoder.decode([String].self, from: data) { return v }
            return fallback
        }
        watchlist = load("watchlist", Asset.defaults)
        menuBar = loadStrings("menuBar", ["BINANCE:BTCUSDT", "FX_IDC:USDJPY"])
        layout = loadRaw("layout", .row)
        carouselSeconds = loadDouble("carouselSeconds", 5)
        showsLogo = loadBool("showsLogo", true)
        showsLabel = loadBool("showsLabel", false)
        showsChange = loadBool("showsChange", true)
        redUp = loadBool("redUp", false)
        converter = Array(loadStrings("converter", ["USD", "JPY", "CNY"]).prefix(Self.converterLimit))
        carouselPausesOnHover = loadBool("carouselPausesOnHover", true)
        menuBarColoring = loadRaw("menuBarColoring", .color)
        changeDisplay = loadRaw("changeDisplay", .percent)
        showsTray = loadBool("showsTray", true)
        density = loadRaw("density", .comfortable)
        defaultRange = loadRaw("defaultRange", .day)
        chartStyle = loadRaw("chartStyle", .area)
        ambientGlow = loadBool("ambientGlow", true)
        appearance = loadRaw("appearance", .auto)
        precision = loadRaw("precision", .smart)
        showsMascot = loadBool("showsMascot", true)
        refreshSeconds = loadDouble("refreshSeconds", 1)
        chartRefreshMinutes = loadDouble("chartRefreshMinutes", 5)
        showsSessionBadges = loadBool("showsSessionBadges", true)
        showsExtendedHours = loadBool("showsExtendedHours", true)
        converterAmount = loadDouble("converterAmount", 100)
    }

    private func save(_ value: Bool, _ key: String) { defaults.set(value, forKey: key) }
    private func save(_ value: Double, _ key: String) { defaults.set(value, forKey: key) }
    private func save(_ value: [String], _ key: String) { defaults.set(value, forKey: key) }
    private func save<T: RawRepresentable>(_ value: T, _ key: String) where T.RawValue == String {
        defaults.set(value.rawValue, forKey: key)
    }
    private func saveEncoded<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? Self.encoder.encode(value), forKey: key)
    }

    /// Every symbol whose quote the app needs right now.
    public var trackedSymbols: Set<String> {
        var result = Set<String>(minimumCapacity: watchlist.count + converter.count)
        for asset in watchlist { result.insert(asset.id) }
        for code in converter {
            if let symbol = Currency.named(code)?.usdSymbol { result.insert(symbol) }
        }
        return result
    }
}

extension Asset {
    public static let defaults: [Asset] = [
        Asset(id: "BINANCE:BTCUSDT", ticker: "BTCUSDT", name: "Bitcoin", kind: .crypto, exchange: "Binance", currency: "USDT", logos: ["crypto/XTVCBTC", "crypto/XTVCUSDT"]),
        Asset(id: "BINANCE:ETHUSDT", ticker: "ETHUSDT", name: "Ethereum", kind: .crypto, exchange: "Binance", currency: "USDT", logos: ["crypto/XTVCETH", "crypto/XTVCUSDT"]),
        Asset(id: "FX_IDC:USDJPY", ticker: "USDJPY", name: "USD / JPY", kind: .forex, exchange: "ICE", currency: "JPY", logos: ["country/US", "country/JP"]),
        Asset(id: "FX_IDC:CNYJPY", ticker: "CNYJPY", name: "CNY / JPY", kind: .forex, exchange: "ICE", currency: "JPY", logos: ["country/CN", "country/JP"]),
        Asset(id: "NASDAQ:AAPL", ticker: "AAPL", name: "Apple Inc.", kind: .stock, exchange: "NASDAQ", currency: "USD", logos: ["apple"]),
        Asset(id: "TVC:GOLD", ticker: "GOLD", name: "Gold", kind: .commodity, exchange: "TVC", currency: "USD", logos: ["metal/gold"]),
    ]
}
