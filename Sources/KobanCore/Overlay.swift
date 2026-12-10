import Foundation

/// A source of prices and charts the user can switch on and put in order (数据源).
public enum DataSource: String, Codable, Sendable, CaseIterable, Identifiable {
    case tradingView, tencent, longbridge
    public var id: String { rawValue }
}

/// What one source has for a symbol right now.
struct SourceQuote {
    var quote: Quote?
    /// Real time and recently fetched; a delayed or stale quote is only a fallback.
    var live: Bool
}

extension DataSource {
    /// The first live quote in the user's order, else the first quote at all.
    static func pick(_ candidates: [SourceQuote]) -> Quote? {
        candidates.first { $0.live && $0.quote != nil }?.quote ?? candidates.first { $0.quote != nil }?.quote
    }
}

/// A price from a second source (Tencent, Longbridge), laid over TradingView's quote; times are Unix seconds.
struct PriceSnapshot: Equatable, Sendable {
    struct Leg: Equatable, Sendable {
        var price: Double
        var time: Double
    }

    var price: Double
    var previousClose: Double?
    var open: Double?
    var high: Double?
    var low: Double?
    var time: Double
    var priceScale: Int
    var pre: Leg?
    var post: Leg?
    var overnight: Leg?

    /// This snapshot as a quote for `symbol`. `base` (TradingView's quote, when there is one) lends its
    /// price scale and previous close, and its delay when this snapshot is not fresher by half of it (it
    /// is then just as late). The session is `session` (TradingView's, while it is connected) or the
    /// market clock's; the pre-market, after-hours or overnight price is that session's leg, when newer
    /// than the regular price.
    func quote(base: Quote?, session: Quote.Session?, symbol: String, allowNight: Bool, now: Date = Date()) -> Quote {
        let previous = previousClose ?? base?.previousClose
        let change = previous.map { price - $0 } ?? 0
        var delay = 0
        if let base, base.delay > 0, time - (base.time?.timeIntervalSince1970 ?? 0) < Double(base.delay) / 2 {
            delay = base.delay
        }
        var quote = Quote(
            price: price, change: change,
            changePercent: previous.flatMap { $0 == 0 ? nil : change / $0 * 100 } ?? 0,
            previousClose: previous, open: open, high: high, low: low,
            delay: delay, priceScale: base?.priceScale ?? priceScale,
            time: Date(timeIntervalSince1970: time)
        )
        quote.session = session ?? MarketHours.session(symbol, self, now: now)
        let regularTime = time
        let candidate: (Leg, Quote.Session)? = switch quote.session {
        case .pre: pre.map { ($0, .pre) }
        case .post: post.map { ($0, .post) }
        case .closed, .overnight: allowNight ? overnight.map { ($0, .overnight) } : nil
        case .regular: nil
        }
        if let (leg, legSession) = candidate, leg.time > regularTime {
            let change = leg.price - price
            quote.extended = Quote.Extended(price: leg.price, change: change, changePercent: price == 0 ? 0 : change / price * 100,
                                            time: Date(timeIntervalSince1970: leg.time), session: legSession)
            quote.session = legSession
        }
        return quote
    }
}

/// When a market trades, for quotes without TradingView's session: each market's opening hours in its
/// own time zone (a lunch break counts as open), and a stock last traded on an earlier local date is closed,
/// which also covers holidays.
enum MarketHours {
    static func session(_ symbol: String, _ snapshot: PriceSnapshot, now: Date) -> Quote.Session {
        let exchange = symbol.split(separator: ":").first.map(String.init) ?? ""
        switch exchange {
        case "NASDAQ", "NYSE", "AMEX", "ARCA", "BATS", "CBOE", "OTC": return us(snapshot, now: now)
        case "HKEX": return stock(snapshot, now: now, zone: "Asia/Hong_Kong", opens: 930, closes: 1610)
        case "SSE", "SZSE": return stock(snapshot, now: now, zone: "Asia/Shanghai", opens: 930, closes: 1500)
        case "TSE": return stock(snapshot, now: now, zone: "Asia/Tokyo", opens: 900, closes: 1530)
        case "FX_IDC", "FX", "OANDA": return aroundTheWeek(now: now, dailyBreak: false)
        case "TVC", "COMEX", "NYMEX": return aroundTheWeek(now: now, dailyBreak: true)
        default:
            // shortcut: other markets read as trading while their price moved in the last 15 minutes.
            return snapshot.time > now.timeIntervalSince1970 - 15 * 60 ? .regular : .closed
        }
    }

    /// 04:00 pre-market, 09:30 regular, 16:00 after-hours, 20:00 overnight (Blue Ocean, Sunday to Thursday nights).
    private static func us(_ snapshot: PriceSnapshot, now: Date) -> Quote.Session {
        let (calendar, weekday, hhmm) = clock(now, "America/New_York")
        let weekdays = (2...6).contains(weekday)
        let today = calendar.isDate(Date(timeIntervalSince1970: snapshot.time), inSameDayAs: now)
        switch hhmm {
        case 400..<930 where weekdays:
            let opened = calendar.date(bySettingHour: 4, minute: 0, second: 0, of: now)!.timeIntervalSince1970
            return (snapshot.pre?.time ?? 0) >= opened ? .pre : .closed
        case 930..<1600 where weekdays: return today ? .regular : .closed
        case 1600..<2000 where weekdays: return today ? .post : .closed
        // Overnight reads as closed here; `merged` turns it into .overnight when its leg is newer.
        default: return .closed
        }
    }

    private static func stock(_ snapshot: PriceSnapshot, now: Date, zone: String, opens: Int, closes: Int) -> Quote.Session {
        let (calendar, weekday, hhmm) = clock(now, zone)
        guard (2...6).contains(weekday), (opens..<closes).contains(hhmm),
              calendar.isDate(Date(timeIntervalSince1970: snapshot.time), inSameDayAs: now) else { return .closed }
        return .regular
    }

    /// FX and CME metals and energy: Sunday 17:00 (18:00 for futures) to Friday 17:00 New York time,
    /// futures with a 17:00–18:00 break each day.
    private static func aroundTheWeek(now: Date, dailyBreak: Bool) -> Quote.Session {
        let (_, weekday, hhmm) = clock(now, "America/New_York")
        let reopens = dailyBreak ? 1800 : 1700
        switch weekday {
        case 7: return .closed
        case 1: return hhmm >= reopens ? .regular : .closed
        case 6: return hhmm < 1700 ? .regular : .closed
        default: return dailyBreak && (1700..<1800).contains(hhmm) ? .closed : .regular
        }
    }

    private static func clock(_ date: Date, _ zone: String) -> (Calendar, Int, Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        return (calendar, parts.weekday!, parts.hour! * 100 + parts.minute!)
    }
}
