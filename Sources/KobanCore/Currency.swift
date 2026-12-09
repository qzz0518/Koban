import Foundation
import Synchronization

/// A unit the converter can hold an amount in: a fiat currency or a coin.
public struct Currency: Identifiable, Hashable, Sendable {
    public let code: String
    public let isCrypto: Bool
    public let logo: String
    /// The symbol that prices this currency against the dollar: dollars per coin
    /// for crypto, units per dollar for fiat. Nil for the dollar itself.
    public let usdSymbol: String?

    public var id: String { code }

    init(code: String, isCrypto: Bool) {
        self.code = code
        self.isCrypto = isCrypto
        self.logo = isCrypto ? "crypto/XTVC\(code)" : "country/\(code.prefix(2))"
        if code == "USD" {
            self.usdSymbol = nil
        } else {
            self.usdSymbol = isCrypto ? "CRYPTO:\(code)USD" : "FX_IDC:USD\(code)"
        }
    }

    private static let localizedNameCache = Mutex<[String: [String: String]]>([:])
    /// Pre-populated lock-free table for the app's main bundle locale (99.9% of calls).
    private static let mainLocaleID: String = L10n.locale().identifier
    private static let mainLocaleNames: [String: String] = {
        let locale = L10n.locale()
        var map: [String: String] = [:]
        map.reserveCapacity(all.count)
        for c in all {
            map[c.code] = c.isCrypto ? (coinNames[c.code] ?? c.code) : (locale.localizedString(forCurrencyCode: c.code) ?? c.code)
        }
        return map
    }()

    public func name(locale: Locale = .current) -> String {
        if isCrypto { return Self.coinNames[code] ?? code }
        let localeID = locale.identifier
        if localeID == Self.mainLocaleID, let hit = Self.mainLocaleNames[code] {
            return hit
        }
        if let hit = Self.localizedNameCache.withLock({ $0[localeID]?[code] }) {
            return hit
        }
        let resolved = locale.localizedString(forCurrencyCode: code) ?? code
        Self.localizedNameCache.withLock { $0[localeID, default: [:]][code] = resolved }
        return resolved
    }

    @inline(__always)
    public static func named(_ code: String) -> Currency? { byCode[code] }

    /// Zero-allocation lookup by 3-byte ASCII currency code (for 6-char forex tickers like `USDJPY`).
    @inline(__always)
    static func namedASCII3(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8) -> Currency? {
        let key = (UInt32(b0) << 16) | (UInt32(b1) << 8) | UInt32(b2)
        return byCodeASCII3[key]
    }

    // Every code below was checked on 2026-12-08: each fiat has a live
    // `FX_IDC:USD<code>` quote and a `country/<XX>` logo, each coin a live
    // `CRYPTO:<code>USD` quote and a `crypto/XTVC<code>` logo. Left out: RON
    // (quote days old), BGN (euro since 2026), and APT, HYPE, WLD, ARB, TAO
    // (no CRYPTO: index).
    public static let fiat: [Currency] = [
        "USD", "EUR", "JPY", "CNY", "HKD", "TWD", "GBP", "AUD", "CAD", "CHF", "SGD", "KRW",
        "THB", "MYR", "VND", "PHP", "IDR", "INR", "NZD", "SEK", "NOK", "DKK", "PLN", "CZK",
        "HUF", "TRY", "RUB", "BRL", "MXN", "ZAR", "AED", "SAR", "ILS", "MOP",
        "KHR", "NPR", "LKR", "BDT", "PKR", "MNT", "KZT", "QAR", "KWD", "BHD", "EGP", "NGN",
        "KES", "UAH", "ISK", "ARS", "CLP", "COP", "PEN",
    ].map { Currency(code: $0, isCrypto: false) }

    public static let crypto: [Currency] = [
        "BTC", "ETH", "SOL", "BNB", "XRP", "DOGE", "ADA", "TRX", "AVAX", "DOT", "LTC", "LINK",
        "TON", "SUI", "USDT", "USDC", "BCH", "XLM", "SHIB", "PEPE", "NEAR", "UNI", "XMR", "ETC",
        "HBAR", "ATOM", "AAVE", "DAI",
    ].map { Currency(code: $0, isCrypto: true) }

    /// TradingView's names for the coins; nobody translates these.
    static let coinNames: [String: String] = [
        "BTC": "Bitcoin", "ETH": "Ethereum", "SOL": "Solana", "BNB": "BNB", "XRP": "XRP",
        "DOGE": "Dogecoin", "ADA": "Cardano", "TRX": "TRON", "AVAX": "Avalanche", "DOT": "Polkadot",
        "LTC": "Litecoin", "LINK": "Chainlink", "TON": "Toncoin", "SUI": "Sui", "USDT": "Tether",
        "USDC": "USD Coin", "BCH": "Bitcoin Cash", "XLM": "Stellar", "SHIB": "Shiba Inu", "PEPE": "Pepe",
        "NEAR": "NEAR Protocol", "UNI": "Uniswap", "XMR": "Monero", "ETC": "Ethereum Classic",
        "HBAR": "Hedera", "ATOM": "Cosmos", "AAVE": "Aave", "DAI": "Dai",
    ]

    public static let all = fiat + crypto

    private static let byCode: [String: Currency] = Dictionary(uniqueKeysWithValues: all.map { ($0.code, $0) })
    private static let byCodeASCII3: [UInt32: Currency] = {
        var map: [UInt32: Currency] = [:]
        map.reserveCapacity(all.count)
        for c in all {
            let bytes = Array(c.code.utf8)
            if bytes.count == 3 {
                let key = (UInt32(bytes[0]) << 16) | (UInt32(bytes[1]) << 8) | UInt32(bytes[2])
                map[key] = c
            }
        }
        return map
    }()
}

public enum Converter {
    /// What one unit of `currency` is worth in dollars, or nil until its quote arrives.
    public static func dollars(per currency: Currency, quotes: [String: Quote]) -> Double? {
        guard let symbol = currency.usdSymbol else { return 1 }
        guard let price = quotes[symbol]?.price, price > 0 else { return nil }
        return currency.isCrypto ? price : 1 / price
    }

    public static func convert(_ amount: Double, from: Currency, to: Currency, quotes: [String: Quote]) -> Double? {
        guard let source = dollars(per: from, quotes: quotes), let target = dollars(per: to, quotes: quotes) else { return nil }
        return amount * source / target
    }
}
