import Foundation

/// How a `ChartRange` maps onto TradingView bars, and how the bars that come
/// back are cut down to that range. Each range aims at roughly 100–400 points.
enum History {
    /// What `symbol_resolved` says about a symbol that the trimming needs.
    struct Symbol: Sendable, Equatable {
        var timeZone: TimeZone
        /// Trades through midnight (crypto, FX, most futures), so "a day" is the last 24 hours.
        var aroundTheClock: Bool
    }

    static func plan(_ range: ChartRange) -> (resolution: String, count: Int) {
        switch range {
        case .hour: ("1", 120)       // 60 one-minute bars, with room for gaps
        case .fourHours: ("1", 300)  // 240 one-minute bars
        case .day: ("5", 300)        // 288 five-minute bars make 24 hours
        case .week: ("30", 400)      // 336 half-hour bars make 7 days
        case .month: ("120", 400)    // 372 two-hour bars make 31 days
        case .quarter: ("1D", 100)
        case .year: ("1D", 400)
        case .all: ("1M", 600)
        }
    }

    /// `.all` falls back to weekly bars when there are fewer months than this.
    static let shortHistory = 24

    static func symbol(from info: [String: Any]) -> Symbol {
        Symbol(
            timeZone: (info["timezone"] as? String).flatMap(TimeZone.init(identifier:)) ?? .gmt,
            aroundTheClock: aroundTheClock(session: info["session"] as? String ?? "")
        )
    }

    /// `24x7`, or any `HHMM-HHMM` span that wraps past midnight or covers the
    /// whole day (`2200-2200` for FX, `1800-1700` for COMEX gold).
    static func aroundTheClock(session: String) -> Bool {
        if session.hasPrefix("24x7") { return true }
        let utf8 = Array(session.utf8)
        let count = utf8.count
        guard count >= 9 else { return false }
        @inline(__always) func parse4(_ start: Int) -> Int? {
            let a = utf8[start], b = utf8[start + 1], c = utf8[start + 2], d = utf8[start + 3]
            guard a >= 48 && a <= 57 && b >= 48 && b <= 57 && c >= 48 && c <= 57 && d >= 48 && d <= 57 else { return nil }
            return Int(a - 48) * 1000 + Int(b - 48) * 100 + Int(c - 48) * 10 + Int(d - 48)
        }
        var i = 0
        while i + 9 <= count {
            if utf8[i + 4] == 45, // '-'
               let start = parse4(i),
               let end = parse4(i + 5) {
                if end <= start { return true }
                i += 9
            } else {
                i += 1
            }
        }
        return false
    }

    /// Bars as `[time, open, high, low, close, volume]` from `timescale_update`.
    static func candles(from bars: [[Any]]) -> [Candle] {
        var result: [Candle] = []
        result.reserveCapacity(bars.count)
        for values in bars {
            let count = values.count
            guard count >= 5,
                  let time = values[0] as? Double,
                  let open = values[1] as? Double,
                  let high = values[2] as? Double,
                  let low = values[3] as? Double,
                  let close = values[4] as? Double else { continue }
            var volume = 0.0
            if count > 5 {
                guard let v = values[5] as? Double else { continue }
                volume = v
                var valid = true
                for extra in 6..<count where !(values[extra] is Double) {
                    valid = false
                    break
                }
                if !valid { continue }
            }
            result.append(Candle(
                time: Date(timeIntervalSince1970: time),
                open: open, high: high, low: low, close: close,
                volume: volume
            ))
        }
        return result
    }

    /// Keeps the bars that belong to `range`, counted back from the last bar
    /// rather than from now, so a weekend or a holiday still shows its last session.
    static func trim(_ candles: [Candle], range: ChartRange, symbol: Symbol) -> [Candle] {
        guard let last = candles.last?.time else { return [] }
        if range == .all { return candles }

        let cutoff: Date
        let inclusive: Bool
        switch range {
        case .hour, .fourHours:
            cutoff = last.addingTimeInterval(range == .hour ? -3600 : -4 * 3600)
            inclusive = false
        case .day where symbol.aroundTheClock:
            cutoff = last.addingTimeInterval(-24 * 3600)
            inclusive = false
        case .day:
            // The latest trading day in the exchange's own time zone.
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = symbol.timeZone
            cutoff = calendar.startOfDay(for: last)
            inclusive = true
        case .week:
            cutoff = last.addingTimeInterval(-7 * 24 * 3600)
            inclusive = false
        case .month:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = symbol.timeZone
            guard let start = calendar.date(byAdding: .month, value: -1, to: last) else { return candles }
            cutoff = start
            inclusive = false
        case .quarter:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = symbol.timeZone
            guard let start = calendar.date(byAdding: .month, value: -3, to: last) else { return candles }
            cutoff = start
            inclusive = false
        case .year:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = symbol.timeZone
            guard let start = calendar.date(byAdding: .year, value: -1, to: last) else { return candles }
            cutoff = start
            inclusive = false
        case .all:
            return candles
        }

        // Fast path: candles arrive chronologically sorted, so binary-search the first bar to keep.
        let n = candles.count
        var lo = 0, hi = n
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            let keep = inclusive ? candles[mid].time >= cutoff : candles[mid].time > cutoff
            if keep {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        if lo == 0 { return candles }
        return Array(candles[lo..<n])
    }
}
