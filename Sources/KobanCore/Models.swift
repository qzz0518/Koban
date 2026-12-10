import Foundation

/// One tradable thing, identified by its TradingView symbol (`EXCHANGE:TICKER`).
public struct Asset: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case stock, forex, crypto, index, futures, fund, commodity, other
    }

    public var id: String
    public var ticker: String
    /// Description in the user's language when TradingView has one.
    public var name: String
    public var kind: Kind
    public var exchange: String
    /// Code of the currency the price is quoted in.
    public var currency: String
    /// TradingView logo ids, base first. Two for a pair, one otherwise, none when unknown.
    public var logos: [String]

    public init(id: String, ticker: String, name: String, kind: Kind, exchange: String, currency: String, logos: [String]) {
        self.id = id
        self.ticker = ticker
        self.name = name
        self.kind = kind
        self.exchange = exchange
        self.currency = currency
        self.logos = logos
    }

    /// The second line under the label: currency pairs read as names in the
    /// user's language (`美元 / 日元`), everything else keeps its description.
    public var displayName: String {
        guard kind == .forex, ticker.utf8.count == 6 else { return name }
        let u = ticker.utf8
        let i0 = u.startIndex
        let i1 = u.index(after: i0), i2 = u.index(after: i1)
        let i3 = u.index(after: i2), i4 = u.index(after: i3), i5 = u.index(after: i4)
        guard let base = Currency.namedASCII3(u[i0], u[i1], u[i2]),
              let quote = Currency.namedASCII3(u[i3], u[i4], u[i5]) else { return name }
        let locale = L10n.locale()
        return "\(base.name(locale: locale)) / \(quote.name(locale: locale))"
    }

    /// The two currencies of a forex pair or a coin, for the converter; nil for anything else.
    public var currencyPair: (base: String, quote: String)? {
        switch kind {
        case .forex where ticker.utf8.count == 6:
            let u = ticker.utf8
            let i0 = u.startIndex
            let i1 = u.index(after: i0), i2 = u.index(after: i1)
            let i3 = u.index(after: i2), i4 = u.index(after: i3), i5 = u.index(after: i4)
            guard let base = Currency.namedASCII3(u[i0], u[i1], u[i2]),
                  let quote = Currency.namedASCII3(u[i3], u[i4], u[i5]) else { return nil }
            return (base.code, quote.code)
        case .crypto:
            let lbl = label
            guard Currency.named(lbl)?.isCrypto == true else { return nil }
            let quote = (currency == "USDT" || currency == "USDC" || currency == "USD") ? "USD" : currency
            return Currency.named(quote) != nil ? (lbl, quote) : nil
        default:
            return nil
        }
    }

    /// The short name the menu bar shows: `USD/JPY`, `BTC`, `AAPL`.
    public var label: String {
        switch kind {
        case .forex where ticker.utf8.count == 6:
            "\(ticker.prefix(3))/\(ticker.suffix(3))"
        case .crypto where ticker.hasSuffix(currency) && ticker.utf8.count > currency.utf8.count:
            String(ticker.dropLast(currency.count))
        default:
            ticker
        }
    }
}

public enum Logo {
    public static func url(_ id: String) -> URL {
        URL(string: "https://s3-symbol-logo.tradingview.com/\(id).svg")!
    }

    /// The same logo through the images.weserv.nl image proxy, as a 96 px PNG,
    /// for networks that block TradingView's logo CDN.
    public static func mirrorURL(_ id: String) -> URL {
        var components = URLComponents(string: "https://images.weserv.nl/")!
        components.queryItems = [
            URLQueryItem(name: "url", value: "s3-symbol-logo.tradingview.com/\(id).svg"),
            URLQueryItem(name: "output", value: "png"),
            URLQueryItem(name: "w", value: "96"),
            URLQueryItem(name: "h", value: "96"),
        ]
        return components.url!
    }
}

public struct Quote: Equatable, Sendable {
    public enum Session: String, Sendable { case regular, pre, post, overnight, closed }

    public struct Extended: Equatable, Sendable {
        public var price: Double
        /// Against the last regular-session close (`Quote.price`).
        public var change: Double
        public var changePercent: Double
        public var time: Date?
        public var session: Session

        public init(price: Double, change: Double, changePercent: Double, time: Date? = nil, session: Session) {
            self.price = price
            self.change = change
            self.changePercent = changePercent
            self.time = time
            self.session = session
        }
    }

    public struct Display: Equatable, Sendable {
        public var price: Double
        public var change: Double
        public var changePercent: Double
        /// Baseline for change calculations and the 1-day reference line:
        /// regular close during extended/overnight sessions, `previousClose` otherwise.
        public var reference: Double?
        public var session: Session
        public var isExtended: Bool
    }

    public var price: Double
    /// Against the previous close; for 24-hour markets that is 00:00 UTC.
    public var change: Double
    public var changePercent: Double
    public var previousClose: Double?
    public var open: Double?
    public var high: Double?
    public var low: Double?
    public var session: Session
    /// Seconds the exchange delays this feed by; 0 when it streams live.
    public var delay: Int
    /// 100 means two decimals, 1 means none.
    public var priceScale: Int
    public var time: Date?
    /// Live pre-market, after-hours, or overnight (Blue Ocean ATS) quote when active.
    public var extended: Extended?

    public init(
        price: Double, change: Double, changePercent: Double, previousClose: Double? = nil,
        open: Double? = nil, high: Double? = nil, low: Double? = nil,
        session: Session = .regular, delay: Int = 0, priceScale: Int = 100, time: Date? = nil,
        extended: Extended? = nil
    ) {
        self.price = price
        self.change = change
        self.changePercent = changePercent
        self.previousClose = previousClose
        self.open = open
        self.high = high
        self.low = low
        self.session = session
        self.delay = delay
        self.priceScale = priceScale
        self.time = time
        self.extended = extended
    }

    /// Resolves the price, change, reference line, and session to show in the interface.
    public func display(extendedHours: Bool) -> Display {
        if extendedHours, let ext = extended {
            return Display(
                price: ext.price,
                change: ext.change,
                changePercent: ext.changePercent,
                reference: price,
                session: ext.session,
                isExtended: true
            )
        }
        let visibleSession: Session = (!extendedHours && session == .overnight) ? .closed : session
        return Display(
            price: price,
            change: change,
            changePercent: changePercent,
            reference: previousClose,
            session: visibleSession,
            isExtended: false
        )
    }
}

public struct Candle: Equatable, Sendable {
    public var time: Date
    public var open: Double
    public var high: Double
    public var low: Double
    public var close: Double
    public var volume: Double

    public init(time: Date, open: Double, high: Double, low: Double, close: Double, volume: Double = 0) {
        self.time = time
        self.open = open
        self.high = high
        self.low = low
        self.close = close
        self.volume = volume
    }
}

public enum ChartRange: String, CaseIterable, Codable, Sendable {
    case hour, fourHours, day, week, month, quarter, year, all

    /// Minute bars that follow the live session, extended hours included.
    public var isIntraday: Bool { self == .hour || self == .fourHours || self == .day }
}

public enum PriceText {
    /// Cached locale-specific formatting tokens probed once from Foundation so the fast path
    /// matches `Double.formatted(...)` byte-for-byte on standard Latin-digit locales.
    private struct LocaleProfile: Sendable {
        let canUseFastPath: Bool
        let decimalBytes: [UInt8]
        let groupingBytes: [UInt8]
        let minusBytes: [UInt8]
        let plusBytes: [UInt8]
        let percentPrefix: [UInt8]
        let percentSuffix: [UInt8]
        let usesGrouping: Bool

        static let current: LocaleProfile = {
            let sample = (1234567.89).formatted(.number.precision(.fractionLength(2)))
            let negSample = (-1.5).formatted(.number.precision(.fractionLength(1)))
            let pctPos = (0.0123).formatted(.percent.precision(.fractionLength(2)).sign(strategy: .always(includingZero: false)))

            // Verify standard ASCII digits and 3-digit grouping (`1<g>234<g>567<d>89`).
            let bytes = Array(sample.utf8)
            guard bytes.first == 0x31, bytes.count >= 10,
                  bytes[bytes.count - 2] == 0x38, bytes[bytes.count - 1] == 0x39 else {
                return LocaleProfile(canUseFastPath: false, decimalBytes: [], groupingBytes: [], minusBytes: [], plusBytes: [], percentPrefix: [], percentSuffix: [], usesGrouping: false)
            }
            // Extract decimal separator between "7" and "89".
            guard let sevenIdx = bytes.lastIndex(of: 0x37) else {
                return LocaleProfile(canUseFastPath: false, decimalBytes: [], groupingBytes: [], minusBytes: [], plusBytes: [], percentPrefix: [], percentSuffix: [], usesGrouping: false)
            }
            let decBytes = Array(bytes[(sevenIdx + 1)..<(bytes.count - 2)])
            // Extract grouping separator between "1" and "234", and verify it repeats between "234" and "567".
            let prefixBytes = Array(bytes[0...sevenIdx])
            let usesGrouping: Bool
            let grpBytes: [UInt8]
            if prefixBytes == [0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37] {
                usesGrouping = false
                grpBytes = []
            } else {
                // Must start with '1', then grp, then "234", then grp, then "567"
                guard let twoIdx = prefixBytes.firstIndex(of: 0x32), twoIdx > 1 else {
                    return LocaleProfile(canUseFastPath: false, decimalBytes: [], groupingBytes: [], minusBytes: [], plusBytes: [], percentPrefix: [], percentSuffix: [], usesGrouping: false)
                }
                grpBytes = Array(prefixBytes[1..<twoIdx])
                let expected: [UInt8] = [0x31] + grpBytes + [0x32, 0x33, 0x34] + grpBytes + [0x35, 0x36, 0x37]
                guard prefixBytes == expected else {
                    return LocaleProfile(canUseFastPath: false, decimalBytes: [], groupingBytes: [], minusBytes: [], plusBytes: [], percentPrefix: [], percentSuffix: [], usesGrouping: false)
                }
                usesGrouping = true
            }
            // Extract minus sign from negSample (`<minus>1<d>5`)
            let negBytes = Array(negSample.utf8)
            guard let oneIdx = negBytes.firstIndex(of: 0x31) else {
                return LocaleProfile(canUseFastPath: false, decimalBytes: [], groupingBytes: [], minusBytes: [], plusBytes: [], percentPrefix: [], percentSuffix: [], usesGrouping: false)
            }
            let minusBytes = Array(negBytes[0..<oneIdx])
            // Extract plus sign and percent prefix/suffix from pctPos (`<plus><prefix>1<d>23<suffix>`)
            let pctBytes = Array(pctPos.utf8)
            guard let pctOneIdx = pctBytes.firstIndex(of: 0x31),
                  let pctThreeIdx = pctBytes.lastIndex(of: 0x33) else {
                return LocaleProfile(canUseFastPath: false, decimalBytes: [], groupingBytes: [], minusBytes: [], plusBytes: [], percentPrefix: [], percentSuffix: [], usesGrouping: false)
            }
            let beforeNum = Array(pctBytes[0..<pctOneIdx])
            // Expect plus sign at start of beforeNum
            guard beforeNum.first == 0x2B else { // '+'
                return LocaleProfile(canUseFastPath: false, decimalBytes: [], groupingBytes: [], minusBytes: [], plusBytes: [], percentPrefix: [], percentSuffix: [], usesGrouping: false)
            }
            let plusBytes: [UInt8] = [0x2B]
            let pctPrefix = Array(beforeNum.dropFirst())
            let pctSuffix = Array(pctBytes[(pctThreeIdx + 1)...])
            return LocaleProfile(
                canUseFastPath: true,
                decimalBytes: decBytes,
                groupingBytes: grpBytes,
                minusBytes: minusBytes,
                plusBytes: plusBytes,
                percentPrefix: pctPrefix,
                percentSuffix: pctSuffix,
                usesGrouping: usesGrouping
            )
        }()
    }

    private static let pow10: [Double] = [
        1, 10, 100, 1_000, 10_000, 100_000, 1_000_000, 10_000_000, 100_000_000, 1_000_000_000,
    ]
    private static let pow10UInt: [UInt64] = [
        1, 10, 100, 1_000, 10_000, 100_000, 1_000_000, 10_000_000, 100_000_000, 1_000_000_000,
    ]

    /// `compact` keeps about five significant digits, for the menu bar.
    /// `smart` drops decimals that carry no information at the price's
    /// magnitude: a four-digit price shows cents, not `3,772.190`. It depends on
    /// the magnitude only, never on the digits, so a ticking price keeps its width.
    public static func string(_ value: Double, scale: Int, compact: Bool = false, smart: Bool = false) -> String {
        let fraction = decimals(value, scale: scale, compact: compact, smart: smart)
        let profile = LocaleProfile.current
        guard profile.canUseFastPath, value.isFinite, fraction >= 0, fraction <= 8 else {
            return value.formatted(.number.precision(.fractionLength(fraction)))
        }
        let mag = abs(value)
        let mult = pow10[fraction]
        let scaled = (mag * mult).rounded(.toNearestOrEven)
        guard scaled < 9_007_199_254_740_992.0 else { // 2^53 exact integer bound
            return value.formatted(.number.precision(.fractionLength(fraction)))
        }
        let scaledInt = UInt64(scaled)
        let isNegative = value < 0 && scaledInt > 0
        return formatFixed(
            scaledInt: scaledInt,
            fractionDigits: fraction,
            signBytes: isNegative ? profile.minusBytes : nil,
            prefixBytes: nil,
            suffixBytes: nil,
            profile: profile
        )
    }

    @inline(__always)
    public static func decimals(_ value: Double, scale: Int, compact: Bool = false, smart: Bool = false) -> Int {
        var decimals = digitCount(max(scale, 1)) - 1
        let mag = abs(value)
        if smart, mag >= 1000 { decimals = min(decimals, 2) }
        if compact {
            let whole = mag < 1 ? 1 : (mag < 1e15 ? digitCount(UInt64(mag)) : 16)
            decimals = min(decimals, max(0, 5 - whole))
        }
        return decimals
    }

    public static func percent(_ value: Double) -> String {
        let fraction = abs(value) >= 10 ? 1 : 2
        let profile = LocaleProfile.current
        guard profile.canUseFastPath, value.isFinite else {
            return (value / 100).formatted(.percent.precision(.fractionLength(fraction)).sign(strategy: .always(includingZero: false)))
        }
        let mag = abs(value)
        let scaled = (mag * pow10[fraction]).rounded(.toNearestOrEven)
        guard scaled < 9_007_199_254_740_992.0 else {
            return (value / 100).formatted(.percent.precision(.fractionLength(fraction)).sign(strategy: .always(includingZero: false)))
        }
        let scaledInt = UInt64(scaled)
        let sign: [UInt8]? = scaledInt == 0 ? nil : (value > 0 ? profile.plusBytes : profile.minusBytes)
        return formatFixed(
            scaledInt: scaledInt,
            fractionDigits: fraction,
            signBytes: sign,
            prefixBytes: profile.percentPrefix,
            suffixBytes: profile.percentSuffix,
            profile: profile
        )
    }

    /// Public helper for formatting fixed-fraction numbers (used by converter and change labels).
    public static func fixed(_ value: Double, fractionDigits: Int, alwaysSign: Bool = false) -> String {
        let profile = LocaleProfile.current
        guard profile.canUseFastPath, value.isFinite, fractionDigits >= 0, fractionDigits <= 8 else {
            let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(fractionDigits))
            if alwaysSign {
                return value.formatted(style.sign(strategy: .always(includingZero: false)))
            }
            return value.formatted(style)
        }
        let mag = abs(value)
        let scaled = (mag * pow10[fractionDigits]).rounded(.toNearestOrEven)
        guard scaled < 9_007_199_254_740_992.0 else {
            let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(fractionDigits))
            return alwaysSign ? value.formatted(style.sign(strategy: .always(includingZero: false))) : value.formatted(style)
        }
        let scaledInt = UInt64(scaled)
        let sign: [UInt8]?
        if scaledInt == 0 {
            sign = nil
        } else if value < 0 {
            sign = profile.minusBytes
        } else if alwaysSign {
            sign = profile.plusBytes
        } else {
            sign = nil
        }
        return formatFixed(
            scaledInt: scaledInt,
            fractionDigits: fractionDigits,
            signBytes: sign,
            prefixBytes: nil,
            suffixBytes: nil,
            profile: profile
        )
    }

    @inline(__always)
    private static func digitCount(_ n: Int) -> Int {
        if n < 10 { return 1 }
        if n < 100 { return 2 }
        if n < 1_000 { return 3 }
        if n < 10_000 { return 4 }
        if n < 100_000 { return 5 }
        if n < 1_000_000 { return 6 }
        if n < 10_000_000 { return 7 }
        if n < 100_000_000 { return 8 }
        var x = n, count = 0
        while x > 0 { x /= 10; count += 1 }
        return max(1, count)
    }

    @inline(__always)
    private static func digitCount(_ n: UInt64) -> Int {
        if n < 10 { return 1 }
        if n < 100 { return 2 }
        if n < 1_000 { return 3 }
        if n < 10_000 { return 4 }
        if n < 100_000 { return 5 }
        if n < 1_000_000 { return 6 }
        if n < 10_000_000 { return 7 }
        if n < 100_000_000 { return 8 }
        var x = n, count = 0
        while x > 0 { x /= 10; count += 1 }
        return max(1, count)
    }

    private static func formatFixed(
        scaledInt: UInt64,
        fractionDigits: Int,
        signBytes: [UInt8]?,
        prefixBytes: [UInt8]?,
        suffixBytes: [UInt8]?,
        profile: LocaleProfile
    ) -> String {
        let div = pow10UInt[fractionDigits]
        var intPart = scaledInt / div
        var fracPart = scaledInt % div

        // Write reversed integer digits onto a stack buffer (no heap allocation, macOS 15+ compatible).
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 24) { intRev in
            var intLen = 0
            if intPart == 0 {
                intRev[0] = 0x30
                intLen = 1
            } else {
                while intPart > 0 {
                    let q = intPart / 10
                    intRev[intLen] = UInt8(0x30 &+ (intPart &- q &* 10))
                    intLen += 1
                    intPart = q
                }
            }

            let groupCount = profile.usesGrouping ? (intLen - 1) / 3 : 0
            let totalCap = (signBytes?.count ?? 0)
                + (prefixBytes?.count ?? 0)
                + intLen + groupCount * profile.groupingBytes.count
                + (fractionDigits > 0 ? profile.decimalBytes.count + fractionDigits : 0)
                + (suffixBytes?.count ?? 0)

            return String(unsafeUninitializedCapacity: totalCap) { buf in
                var pos = 0
                if let signBytes {
                    for b in signBytes { buf[pos] = b; pos += 1 }
                }
                if let prefixBytes {
                    for b in prefixBytes { buf[pos] = b; pos += 1 }
                }
                var idx = intLen - 1
                while idx >= 0 {
                    buf[pos] = intRev[idx]
                    pos += 1
                    if profile.usesGrouping && idx > 0 && (idx % 3 == 0) {
                        for b in profile.groupingBytes { buf[pos] = b; pos += 1 }
                    }
                    idx -= 1
                }
                if fractionDigits > 0 {
                    for b in profile.decimalBytes { buf[pos] = b; pos += 1 }
                    var fPos = pos + fractionDigits - 1
                    for _ in 0..<fractionDigits {
                        let q = fracPart / 10
                        buf[fPos] = UInt8(0x30 &+ (fracPart &- q &* 10))
                        fPos -= 1
                        fracPart = q
                    }
                    pos += fractionDigits
                }
                if let suffixBytes {
                    for b in suffixBytes { buf[pos] = b; pos += 1 }
                }
                return pos
            }
        }
    }
}
