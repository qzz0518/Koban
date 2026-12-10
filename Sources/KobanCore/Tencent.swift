import Foundation

/// Tencent's public quote pages (`qt.gtimg.cn`, `web.ifzq.gtimg.cn`, `smartbox.gtimg.cn`): no key,
/// served from mainland China. Koban turns to them, when the user allows it, for what TradingView
/// cannot give live: a symbol TradingView has no live quote for (its connection blocked, or the
/// exchange delayed), and charts and search while TradingView is out of reach. They cover US, Hong
/// Kong, A-share and Tokyo stocks, 17 currencies against the dollar, gold, silver and oil; no crypto.
/// Undocumented, like TradingView's: fields can change without notice.
enum Tencent {
    /// A Tencent quote code for a TradingView id (`NASDAQ:AAPL` → `usAAPL`, `HKEX:700` → `hk00700`),
    /// and whether Tencent quotes the pair the other way round (`fxEURUSD` for `USDEUR`).
    static func code(for id: String) -> (code: String, inverted: Bool)? {
        if let fixed = fixedCodes[id] { return (fixed, false) }
        let parts = id.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        let ticker = String(parts[1])
        let digits = ticker.allSatisfy(\.isNumber)
        switch parts[0] {
        case "NASDAQ", "NYSE", "AMEX", "ARCA", "BATS", "CBOE", "OTC": return ("us" + ticker, false)
        case "HKEX" where digits && ticker.count <= 5: return ("hk" + String(repeating: "0", count: 5 - ticker.count) + ticker, false)
        case "SSE" where digits: return ("sh" + ticker, false)
        case "SZSE" where digits: return ("sz" + ticker, false)
        case "TSE" where digits: return ("jp" + ticker, false)
        case "FX_IDC", "FX":
            guard ticker.count == 6 else { return nil }
            let base = ticker.prefix(3), quote = ticker.suffix(3)
            if base == "USD", invertedCurrencies.contains(String(quote)) { return ("fx\(quote)USD", true) }
            return ("fx" + ticker, false)
        default: return nil
        }
    }

    /// Indices and commodities whose TradingView names do not follow from the Tencent code.
    static let fixedCodes = [
        "TVC:GOLD": "hf_XAU", "OANDA:XAUUSD": "hf_XAU", "TVC:SILVER": "hf_XAG", "OANDA:XAGUSD": "hf_XAG",
        "COMEX:GC1!": "hf_GC", "COMEX:SI1!": "hf_SI", "NYMEX:CL1!": "hf_CL",
        "SP:SPX": "usINX", "TVC:SPX": "usINX", "TVC:DJI": "usDJI", "DJ:DJI": "usDJI", "NASDAQ:IXIC": "usIXIC",
        "TVC:HSI": "hkHSI", "HSI:HSI": "hkHSI",
    ]

    /// Tencent quotes these against the dollar as `fx<CODE>USD` only.
    static let invertedCurrencies: Set<String> = ["EUR", "GBP", "AUD", "NZD"]

    /// One `qt.gtimg.cn` answer (GBK, a line `v_<code>="…";` per code) by code, with each US stock's
    /// exchange-suffixed code (`usAAPL.OQ`) that the chart pages need. Unknown codes, zero prices and
    /// times more than a minute ahead are left out.
    static func snapshots(from data: Data, now: Date = Date()) -> [String: (snapshot: PriceSnapshot, chartCode: String?)] {
        let text = String(data: data, encoding: gbk) ?? String(decoding: data, as: UTF8.self)
        var result: [String: (PriceSnapshot, String?)] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("v_"), let eq = line.firstIndex(of: "=") else { continue }
            let code = String(line[line.index(line.startIndex, offsetBy: 2)..<eq])
            let body = line[line.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: "\";"))
            guard let parsed = parse(code: code, body: body), parsed.0.time <= now.timeIntervalSince1970 + 60 else { continue }
            result[code] = parsed
        }
        return result
    }

    private static func parse(code: String, body: String) -> (PriceSnapshot, String?)? {
        if code.hasPrefix("hf_") {
            // price, change %, bid, ask, high, low, HH:mm:ss, previous settlement, open, …, date, name (Beijing time)
            let f = body.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard f.count > 12, let price = Double(f[0]), price > 0,
                  let time = date("\(f[12]) \(f[6])", "yyyy-MM-dd HH:mm:ss", "Asia/Shanghai") else { return nil }
            return (PriceSnapshot(price: price, previousClose: positive(f[7]), open: positive(f[8]), high: positive(f[4]),
                                  low: positive(f[5]), time: time, priceScale: scale(f[0])), nil)
        }
        let f = body.split(separator: "~", omittingEmptySubsequences: false).map(String.init)
        guard f.count > 13 else { return nil }
        if f[0] == "310" {
            // FX: name, pair, price, -, yyyyMMddHHmmss (Beijing), previous close, open, high, low
            guard let price = Double(f[3]), price > 0, let time = date(f[5], "yyyyMMddHHmmss", "Asia/Shanghai") else { return nil }
            return (PriceSnapshot(price: price, previousClose: positive(f[6]), open: positive(f[7]), high: positive(f[8]),
                                  low: positive(f[9]), time: time, priceScale: scale(f[3])), nil)
        }
        guard f.count > 34, let price = Double(f[3]), price > 0 else { return nil }
        let time: Double?
        switch f[0] {
        case "200": time = date(f[30], "yyyy-MM-dd HH:mm:ss", "America/New_York")
        case "100": time = date(f[30], "yyyy/MM/dd HH:mm:ss", "Asia/Hong_Kong")
        case "1", "51": time = date(f[30], "yyyyMMddHHmmss", "Asia/Shanghai")
        case "351": time = date(f[30], "yyyy-MM-dd HH:mm:ss", "Asia/Shanghai") // Tokyo's, in Beijing time
        default: time = nil
        }
        guard let time else { return nil }
        return (PriceSnapshot(price: price, previousClose: positive(f[4]), open: positive(f[5]), high: positive(f[33]),
                              low: positive(f[34]), time: time, priceScale: scale(f[3])),
                f[0] == "200" ? "us" + f[2] : nil)
    }

    /// `1 / price` for a pair Tencent quotes the other way round; high and low swap places.
    static func inverted(_ s: PriceSnapshot) -> PriceSnapshot {
        func flip(_ v: Double?) -> Double? { v.flatMap { $0 == 0 ? nil : 1 / $0 } }
        var r = s
        r.price = 1 / s.price
        r.previousClose = flip(s.previousClose)
        r.open = flip(s.open)
        r.high = flip(s.low)
        r.low = flip(s.high)
        r.priceScale = 100_000
        return r
    }

    /// The pre-market, after-hours or overnight price from `UsMinute` (`pandata`), by New York clock.
    static func extendedLeg(from data: Data) -> (leg: PriceSnapshot.Leg, session: Quote.Session)? {
        guard let entry = firstEntry(data), let pan = entry["pandata"] as? [String: Any],
              let price = (pan["last"] as? String).flatMap(Double.init), price > 0,
              let text = pan["time"] as? String, let time = date(text, "yyyy-MM-dd HH:mm:ss", "America/New_York") else { return nil }
        let hhmm = Int(text.suffix(8).prefix(5).replacingOccurrences(of: ":", with: "")) ?? 0
        let session: Quote.Session = (400..<930).contains(hhmm) ? .pre : (1600..<2000).contains(hhmm) ? .post : .overnight
        return (PriceSnapshot.Leg(price: price, time: time), session)
    }

    /// New York's clock is outside 09:30–16:00 on a weekday, or it is the weekend.
    static func outsideUSRegularHours(_ now: Date = Date()) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let p = calendar.dateComponents([.weekday, .hour, .minute], from: now)
        let hhmm = p.hour! * 100 + p.minute!
        return !(2...6).contains(p.weekday!) || !(930..<1600).contains(hhmm)
    }

    // MARK: Charts

    /// The page with `range`'s history, or nil where Tencent has none (Tokyo, commodities,
    /// currencies beyond a day). US stocks need their exchange-suffixed code.
    static func chartURL(code: String, chartCode: String?, range: ChartRange) -> URL? {
        let us = code.hasPrefix("us"), fx = code.hasPrefix("fx")
        guard us || fx || ["hk", "sh", "sz"].contains(String(code.prefix(2))) else { return nil }
        let page = "https://web.ifzq.gtimg.cn/appstock/app/"
        if us, chartCode == nil { return nil }
        let c = chartCode ?? code
        switch range {
        case .hour, .fourHours, .day: return URL(string: page + (us ? "UsMinute/query?code=" : "minute/query?code=") + c)
        case .week where !fx: return URL(string: page + (us ? "dayus/query?code=" : "day/query?code=") + c)
        case .month, .quarter, .year: return fx ? nil : URL(string: page + "fqkline/get?param=\(c),day,,,320,qfq")
        case .all: return fx ? nil : URL(string: page + "fqkline/get?param=\(c),month,,,320,qfq")
        case .week: return nil
        }
    }

    /// Bars from a chart page: minute lines (`"HHMM price volume …"`, one day or five) in five- or
    /// thirty-minute bars for a day or a week, one-minute points for an hour or four; or K-lines
    /// (`[date, open, close, high, low, volume]`).
    static func candles(from data: Data, range: ChartRange, zone: TimeZone) -> [Candle] {
        guard let entry = firstEntry(data) else { return [] }
        if let klines = entry.first(where: { ["day", "qfqday", "month", "qfqmonth"].contains($0.key) })?.value as? [[Any]] {
            return klines.compactMap { row in
                let v = row.map { ($0 as? String) ?? "" }
                guard v.count >= 5, let time = date(v[0], "yyyy-MM-dd", zone.identifier),
                      let o = Double(v[1]), let c = Double(v[2]), let h = Double(v[3]), let l = Double(v[4]) else { return nil }
                return Candle(time: Date(timeIntervalSince1970: time), open: o, high: h, low: l, close: c, volume: v.count > 5 ? Double(v[5]) ?? 0 : 0)
            }
        }
        var days: [(String, [String])] = []
        if let day = entry["data"] as? [String: Any], let lines = day["data"] as? [String] {
            days = [(day["date"] as? String ?? "", lines)]
        } else if let list = entry["data"] as? [[String: Any]] {
            days = list.compactMap { d in (d["data"] as? [String]).map { (d["date"] as? String ?? "", $0) } }
        }
        var points: [Candle] = []
        for (day, lines) in days {
            for line in lines {
                let v = line.split(separator: " ")
                guard v.count >= 2, let price = Double(v[1]), price > 0,
                      let time = date(day + v[0], "yyyyMMddHHmm", zone.identifier) else { continue }
                points.append(Candle(time: Date(timeIntervalSince1970: time), open: price, high: price, low: price, close: price, volume: 0))
            }
        }
        points.sort { $0.time < $1.time }
        let minutes = range == .week ? 30 : range == .day ? 5 : 1
        return minutes == 1 ? points : bucket(points, minutes: minutes)
    }

    /// Minute points rolled into `minutes`-wide bars.
    static func bucket(_ points: [Candle], minutes: Int) -> [Candle] {
        var bars: [Candle] = []
        let width = Double(minutes * 60)
        for p in points {
            let start = Date(timeIntervalSince1970: (p.time.timeIntervalSince1970 / width).rounded(.down) * width)
            if let last = bars.last, last.time == start {
                bars[bars.count - 1].high = max(last.high, p.high)
                bars[bars.count - 1].low = min(last.low, p.low)
                bars[bars.count - 1].close = p.close
            } else {
                bars.append(Candle(time: start, open: p.open, high: p.high, low: p.low, close: p.close, volume: 0))
            }
        }
        return bars
    }

    /// The time zone Tencent's minute lines and K-line dates are written in.
    static func zone(for code: String) -> TimeZone {
        let id = code.hasPrefix("us") ? "America/New_York" : code.hasPrefix("hk") ? "Asia/Hong_Kong" : "Asia/Shanghai"
        return TimeZone(identifier: id)!
    }

    // MARK: Search

    /// `smartbox.gtimg.cn` hits (`v_hint=` then `hk~00700~<name>~tencent~GP^…` in quotes) as assets with
    /// TradingView ids, so a watchlist built through either source works with both.
    static func results(fromSearch data: Data) -> SearchResults {
        let raw = String(decoding: data, as: UTF8.self)
        guard let open = raw.firstIndex(of: "\""), let close = raw.lastIndex(of: "\""), open < close else { return SearchResults() }
        let escaped = String(raw[raw.index(after: open)..<close])
        let text = (try? JSONSerialization.jsonObject(with: Data("\"\(escaped)\"".utf8), options: .fragmentsAllowed) as? String) ?? escaped
        var results = SearchResults()
        for entry in text.split(separator: "^") {
            let f = entry.split(separator: "~", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 5, let asset = asset(market: f[0], code: f[1], name: displayName(f[2]), type: f[4]) else { continue }
            // 权证 (QZ), 牛熊证 and bonds fold away, as TradingView's do.
            if ["QZ", "NZ", "NX", "ZQ"].contains(where: f[4].hasPrefix) { results.derivatives.append(asset) } else { results.assets.append(asset) }
        }
        return results
    }

    private static func asset(market: String, code: String, name: String, type: String) -> Asset? {
        let kind: Asset.Kind = type.hasPrefix("ZS") ? .index : (type.hasPrefix("GP") ? .stock : .fund)
        switch market {
        case "us":
            let parts = code.uppercased().split(separator: ".")
            guard parts.count >= 2, let suffix = parts.last else { return nil }
            let exchange = ["OQ": "NASDAQ", "N": "NYSE", "AM": "AMEX", "PS": "OTC"][String(suffix)] ?? "NYSE"
            let symbol = parts.dropLast().joined(separator: ".")
            return Asset(id: "\(exchange):\(symbol)", ticker: symbol, name: name, kind: kind, exchange: exchange, currency: "USD", logos: [])
        case "hk":
            guard let number = Int(code) else { return nil }
            return Asset(id: "HKEX:\(number)", ticker: String(number), name: name, kind: kind, exchange: "HKEX", currency: "HKD", logos: [])
        case "sh", "sz":
            let exchange = market == "sh" ? "SSE" : "SZSE"
            return Asset(id: "\(exchange):\(code)", ticker: code, name: name, kind: kind, exchange: exchange, currency: "CNY", logos: [])
        default:
            return nil
        }
    }

    /// Smartbox writes Latin letters in lower case (`小米集团w`, `小米集团(adr)`); upper case reads right
    /// beside Chinese. Names without Chinese stay as they are.
    private static func displayName(_ name: String) -> String {
        guard name.containsChinese else { return name }
        return String(name.map { $0.isASCII && $0.isLetter ? Character($0.uppercased()) : $0 })
    }

    // MARK: Helpers

    static let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

    /// `data.<code>` of an ifzq page.
    private static func firstEntry(_ data: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = object["data"] as? [String: Any] else { return nil }
        return body.values.first { $0 is [String: Any] } as? [String: Any]
    }

    private static func positive(_ text: String) -> Double? { Double(text).flatMap { $0 > 0 ? $0 : nil } }

    /// `"338.000"` → 1000; at least 100.
    private static func scale(_ text: String) -> Int {
        guard let dot = text.firstIndex(of: ".") else { return 100 }
        return Int(pow(10, Double(min(max(text.distance(from: dot, to: text.endIndex) - 1, 2), 6))))
    }

    // NSCache locks internally, and DateFormatter parses safely from any thread.
    nonisolated(unsafe) private static let formatters = NSCache<NSString, DateFormatter>()

    private static func date(_ text: String, _ format: String, _ zone: String) -> Double? {
        let key = "\(format)|\(zone)" as NSString
        let formatter = formatters.object(forKey: key) ?? {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: zone)
            f.dateFormat = format
            formatters.setObject(f, forKey: key)
            return f
        }()
        return formatter.date(from: text)?.timeIntervalSince1970
    }
}
