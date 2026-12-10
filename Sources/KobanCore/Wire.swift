import Foundation

/// TradingView's socket framing and the shapes of the fields it sends. Pure
/// functions, so everything protocol-specific can be tested without a network.
///
/// Every message is `~m~<length>~m~<payload>`, and one WebSocket text frame can
/// carry several. The length counts UTF-16 code units (a JavaScript string
/// length), not bytes: payloads carry names like 贵州茅台 and トヨタ自動車.
enum Wire {
    /// Distinguishes an explicit JSON `null` (`.clear`) from an omitted key (`nil`).
    enum FieldUpdate<T: Sendable>: Sendable {
        case value(T)
        case clear
    }

    enum SessionMode: String, Sendable {
        case regular
        case extended
        case full24h = "24h"
    }

    /// Typed delta from one `qsd` quote update — zero ObjC bridging, zero `[String: Any]`.
    struct QuoteDelta: Sendable {
        var price: Double?
        var change: Double?
        var changePercent: Double?
        var previousClose: Double?
        var open: Double?
        var high: Double?
        var low: Double?
        var session: Quote.Session?
        var delay: Int?
        var priceScale: Int?
        var time: Double?
        var extendedPrice: FieldUpdate<Double>?
        var extendedChange: FieldUpdate<Double>?
        var extendedChangePercent: FieldUpdate<Double>?
        var extendedTime: FieldUpdate<Double>?
        var subsessions: [String]?
    }

    /// Mutable per-symbol quote accumulator stored off-main in the feed worker.
    struct QuoteState: Sendable {
        var price: Double?
        var change: Double?
        var changePercent: Double?
        var previousClose: Double?
        var open: Double?
        var high: Double?
        var low: Double?
        var session: Quote.Session = .regular
        var delay: Int = 0
        var priceScale: Int = 100
        var time: Double?
        var extendedPrice: Double?
        var extendedChange: Double?
        var extendedChangePercent: Double?
        var extendedTime: Double?
        var subsessionsKnown = false
        var supportsExtended = false
        var supportsNight = false

        mutating func apply(_ delta: QuoteDelta) {
            if let v = delta.price { price = v }
            if let v = delta.change { change = v }
            if let v = delta.changePercent { changePercent = v }
            if let v = delta.previousClose { previousClose = v }
            if let v = delta.open { open = v }
            if let v = delta.high { high = v }
            if let v = delta.low { low = v }
            if let v = delta.session { session = v }
            if let v = delta.delay { delay = v }
            if let v = delta.priceScale { priceScale = v }
            if let v = delta.time { time = v }
            if let u = delta.extendedPrice {
                switch u { case .value(let v): extendedPrice = v; case .clear: extendedPrice = nil }
            }
            if let u = delta.extendedChange {
                switch u { case .value(let v): extendedChange = v; case .clear: extendedChange = nil }
            }
            if let u = delta.extendedChangePercent {
                switch u { case .value(let v): extendedChangePercent = v; case .clear: extendedChangePercent = nil }
            }
            if let u = delta.extendedTime {
                switch u { case .value(let v): extendedTime = v; case .clear: extendedTime = nil }
            }
            if let subs = delta.subsessions {
                subsessionsKnown = true
                supportsExtended = subs.contains("extended") || subs.contains("premarket") || subs.contains("postmarket")
                supportsNight = subs.contains("night") || subs.contains("24h")
            }
        }

        func makeQuote(night: QuoteState? = nil, allowNight: Bool = true) -> Quote? {
            guard let price else { return nil }
            let ch = change ?? previousClose.map { price - $0 } ?? 0
            let chp = changePercent ?? previousClose.flatMap { $0 == 0 ? nil : ch / $0 * 100 } ?? 0

            var effectiveSession = session
            var extended: Quote.Extended?

            switch session {
            case .pre, .post:
                let fresh = extendedTime == nil || time == nil || extendedTime! >= time!
                if fresh, let rtc = extendedPrice {
                    let ech = extendedChange ?? (rtc - price)
                    let echp = extendedChangePercent ?? (price == 0 ? 0 : ech / price * 100)
                    extended = Quote.Extended(
                        price: rtc,
                        change: ech,
                        changePercent: echp,
                        time: extendedTime.map { Date(timeIntervalSince1970: $0) },
                        session: session
                    )
                }
            case .closed:
                if allowNight,
                   let night,
                   night.session == .regular,
                   let nightPrice = night.price,
                   let nightTime = night.time,
                   let regularTime = time,
                   nightTime > regularTime {
                    let nch = nightPrice - price
                    let nchp = price == 0 ? 0 : nch / price * 100
                    extended = Quote.Extended(
                        price: nightPrice,
                        change: nch,
                        changePercent: nchp,
                        time: Date(timeIntervalSince1970: nightTime),
                        session: .overnight
                    )
                    effectiveSession = .overnight
                }
            case .regular, .overnight:
                break
            }

            return Quote(
                price: price,
                change: ch,
                changePercent: chp,
                previousClose: previousClose,
                open: open,
                high: high,
                low: low,
                session: effectiveSession,
                delay: delay,
                priceScale: priceScale,
                time: time.map { Date(timeIntervalSince1970: $0) },
                extended: extended
            )
        }
    }

    /// Typed metadata snapshot used by `Market.resolve(_:)` lookup sessions.
    struct AssetFields: Sendable {
        var shortName: String?
        var description: String?
        var localDescription: String?
        var language: String?
        var type: String?
        var typespecs: [String]?
        var exchange: String?
        var currencyCode: String?
        var logoID: String?
        var baseCurrencyLogoID: String?
        var currencyLogoID: String?

        mutating func merge(_ other: AssetFields) {
            if let v = other.shortName { shortName = v }
            if let v = other.description { description = v }
            if let v = other.localDescription { localDescription = v }
            if let v = other.language { language = v }
            if let v = other.type { type = v }
            if let v = other.typespecs { typespecs = v }
            if let v = other.exchange { exchange = v }
            if let v = other.currencyCode { currencyCode = v }
            if let v = other.logoID { logoID = v }
            if let v = other.baseCurrencyLogoID { baseCurrencyLogoID = v }
            if let v = other.currencyLogoID { currencyLogoID = v }
        }

        func makeAsset(symbol: String, language: String) -> Asset {
            let ticker = shortName ?? String(symbol.split(separator: ":").last ?? "")
            var name = description ?? ticker
            if let local = localDescription, !local.isEmpty,
               self.language?.hasPrefix(language) == true {
                name = local
            }
            return Asset(
                id: symbol,
                ticker: ticker,
                name: name,
                kind: Wire.kind(type: type, typespecs: typespecs ?? []),
                exchange: exchange ?? String(symbol.split(separator: ":").first ?? ""),
                currency: currencyCode ?? "",
                logos: Wire.logos(logo: logoID, base: baseCurrencyLogoID, quote: currencyLogoID)
            )
        }
    }

    /// Typed decoded socket message safe to pass across actors without ObjC bridging.
    enum Message: Sendable {
        case qsd(session: String, symbol: String, ok: Bool, delta: QuoteDelta, asset: AssetFields?)
        case symbolResolved(session: String, symbol: History.Symbol)
        case timescaleUpdate(session: String, candles: [Candle])
        case seriesCompleted(session: String)
        case symbolError(session: String)
        case serverError(session: String, detail: String)
    }

    static func frame(_ payload: String) -> String {
        "~m~\(payload.utf16.count)~m~\(payload)"
    }

    static func frame(_ payload: Substring) -> String {
        "~m~\(payload.utf16.count)~m~\(payload)"
    }

    /// A framed `{"m": method, "p": params}` message.
    static func encode(_ method: String, _ params: [Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: ["m": method, "p": params])) ?? Data()
        return frame(String(decoding: data, as: UTF8.self))
    }

    /// Zero-copy UTF-8 scanner over `~m~<utf16-len>~m~<payload>` frames.
    /// Avoids allocating `[UInt16]`, marker arrays, or UTF-16→UTF-8 re-encoding.
    static func forEachPayload(in text: String, _ body: (Substring) -> Void) {
        let utf8 = text.utf8
        var index = utf8.startIndex
        let end = utf8.endIndex

        @inline(__always)
        func skipMarker() -> Bool {
            let i0 = index
            guard i0 < end, utf8[i0] == 0x7E else { return false } // '~'
            let i1 = utf8.index(after: i0)
            guard i1 < end, utf8[i1] == 0x6D else { return false } // 'm'
            let i2 = utf8.index(after: i1)
            guard i2 < end, utf8[i2] == 0x7E else { return false } // '~'
            index = utf8.index(after: i2)
            return true
        }

        while index < end {
            guard skipMarker() else { break }
            var length = 0
            var digits = 0
            while index < end {
                let b = utf8[index]
                guard b >= 48 && b <= 57 else { break }
                // Guard against absurd overflow on corrupted frames.
                if length > 100_000_000 { return }
                length = length * 10 + Int(b - 48)
                utf8.formIndex(after: &index)
                digits += 1
            }
            guard digits > 0, skipMarker() else { break }
            let payloadStart = index
            var remaining = length
            while remaining > 0 {
                guard index < end else { return }
                let b = utf8[index]
                if b < 0x80 {
                    utf8.formIndex(after: &index)
                    remaining -= 1
                } else if b < 0xE0 {
                    guard let next = utf8.index(index, offsetBy: 2, limitedBy: end) else { return }
                    index = next
                    remaining -= 1
                } else if b < 0xF0 {
                    guard let next = utf8.index(index, offsetBy: 3, limitedBy: end) else { return }
                    index = next
                    remaining -= 1
                } else {
                    guard remaining >= 2, let next = utf8.index(index, offsetBy: 4, limitedBy: end) else { return }
                    index = next
                    remaining -= 2
                }
            }
            body(text[payloadStart..<index])
        }
    }

    /// The payloads in one text frame, in order. Stops at the first malformed
    /// header rather than guessing where the next message starts.
    static func payloads(in text: String) -> [String] {
        var result: [String] = []
        forEachPayload(in: text) { result.append(String($0)) }
        return result
    }

    /// Heartbeats are `~h~<n>` and must be sent back as they came, framed.
    @inline(__always)
    static func isHeartbeat(_ payload: String) -> Bool { payload.hasPrefix("~h~") }

    @inline(__always)
    static func isHeartbeat(_ payload: Substring) -> Bool { payload.hasPrefix("~h~") }

    static func decode(_ payload: String) -> (method: String, params: [Any])? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              let method = object["m"] as? String else { return nil }
        return (method, object["p"] as? [Any] ?? [])
    }

    /// Fast typed decoder for live socket traffic — runs off `@MainActor` with zero ObjC bridging.
    static func decodeMessage(_ payload: Substring, quoteSession: String) -> Message? {
        var slice = payload
        return slice.withUTF8 { buffer -> Message? in
            guard buffer.count > 4, buffer[0] == 0x7B else { return nil } // '{'
            let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: buffer.baseAddress!), count: buffer.count, deallocator: .none)
            let decoder = JSONDecoder()
            guard let env = try? decoder.decode(TypedEnvelope.self, from: data) else { return nil }
            return env.toMessage(quoteSession: quoteSession)
        }
    }

    /// `resolve_symbol` takes the symbol as a `=`-prefixed JSON string.
    static func symbolSpec(_ symbol: String, session: SessionMode = .regular) -> String {
        var payload: [String: String] = ["symbol": symbol, "adjustment": "splits"]
        if session != .regular {
            payload["session"] = session.rawValue
        }
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        return "=" + String(decoding: data, as: UTF8.self)
    }

    /// Maps a US equity symbol (e.g. `NASDAQ:NVDA`) to its Blue Ocean ATS overnight feed (`BOATS:NVDA`).
    static func nightSymbol(for symbol: String) -> String? {
        let parts = symbol.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let exchange = parts[0], ticker = parts[1]
        guard !ticker.isEmpty, exchange != "BOATS", exchange != "BOATS_LS" else { return nil }
        return "BOATS:\(ticker)"
    }

    /// The quote fields Koban asks for: regular & extended-hours prices for `Quote`,
    /// session capabilities (`subsessions`), and descriptions/logos for `Asset`.
    static let quoteFields = [
        "lp", "ch", "chp", "prev_close_price", "open_price", "high_price", "low_price", "lp_time",
        "rtc", "rch", "rchp", "rtc_time",
        "current_session", "update_mode", "pricescale", "subsessions",
        "short_name", "description", "local_description", "language", "type", "typespecs",
        "exchange", "currency_code", "logoid", "base-currency-logoid", "currency-logoid",
    ]

    /// `delayed_streaming_600` means 600 seconds late; `streaming` is live.
    /// shortcut: other modes (such as end-of-day feeds) read as 0; map them if the UI needs to tell.
    static func delay(updateMode: String?) -> Int {
        guard let mode = updateMode, mode.hasPrefix("delayed") else { return 0 }
        guard let underscore = mode.lastIndex(of: "_") else { return 0 }
        return Int(mode[mode.index(after: underscore)...]) ?? 0
    }

    static func session(_ value: String?) -> Quote.Session {
        switch value {
        case "pre_market": .pre
        case "post_market": .post
        // US equities report "night" during 20:00–04:00 ET; the overnight price comes from the `BOATS:` shadow.
        case "out_of_session", "night": .closed
        default: .regular
        }
    }

    static func kind(type: String?, typespecs: [String]) -> Asset.Kind {
        switch type {
        case "stock", "dr": .stock
        case "forex": .forex
        case "spot", "swap", "crypto": .crypto
        case "index": .index
        case "futures": .futures
        case "fund": .fund
        case "commodity": .commodity
        default:
            typespecs.contains("crypto") ? .crypto : typespecs.contains("etf") ? .fund : .other
        }
    }

    /// The asset's own logo when it has one (stocks, indices, commodities,
    /// futures), otherwise base then quote currency (FX and crypto pairs).
    static func logos(logo: String?, base: String?, quote: String?) -> [String] {
        if let logo { return [logo] }
        guard let base else { return [] }
        return quote.map { [base, $0] } ?? [base]
    }

    /// zh, ja or en: the languages TradingView localizes names into that Koban cares about.
    static let userLanguage: String = {
        let preferred = Locale.preferredLanguages.first ?? "en"
        if preferred.hasPrefix("zh") { return "zh" }
        if preferred.hasPrefix("ja") { return "ja" }
        return "en"
    }()

    /// An `Asset` from a quote snapshot, as `Market.resolve` gets it.
    static func asset(symbol: String, fields: [String: Any], language: String) -> Asset {
        let ticker = fields["short_name"] as? String ?? String(symbol.split(separator: ":").last ?? "")
        var name = fields["description"] as? String ?? ticker
        // HKEX reports `zh_TW`, SSE `zh`: either beats English for a Chinese reader.
        if let local = fields["local_description"] as? String, !local.isEmpty,
           (fields["language"] as? String)?.hasPrefix(language) == true {
            name = local
        }
        return Asset(
            id: symbol,
            ticker: ticker,
            name: name,
            kind: kind(type: fields["type"] as? String, typespecs: fields["typespecs"] as? [String] ?? []),
            exchange: fields["exchange"] as? String ?? String(symbol.split(separator: ":").first ?? ""),
            currency: fields["currency_code"] as? String ?? "",
            logos: logos(
                logo: fields["logoid"] as? String,
                base: fields["base-currency-logoid"] as? String,
                quote: fields["currency-logoid"] as? String
            )
        )
    }

    // MARK: - Typed Decodable shapes for TradingView messages

    private struct TypedEnvelope: Decodable {
        let parsed: Parsed?

        enum Parsed {
            case qsd(session: String, body: QSDBody)
            case symbolResolved(session: String, info: SymbolInfo)
            case timescaleUpdate(session: String, candles: [Candle])
            case seriesCompleted(session: String)
            case symbolError(session: String)
            case serverError(session: String, detail: String)
        }

        enum CodingKeys: String, CodingKey { case m, p }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard let method = try container.decodeIfPresent(String.self, forKey: .m) else {
                parsed = nil
                return
            }
            switch method {
            case "qsd":
                var p = try container.nestedUnkeyedContainer(forKey: .p)
                let session = (try? p.decode(String.self)) ?? ""
                if let body = try? p.decode(QSDBody.self) {
                    parsed = .qsd(session: session, body: body)
                } else {
                    parsed = nil
                }
            case "symbol_resolved":
                var p = try container.nestedUnkeyedContainer(forKey: .p)
                let session = (try? p.decode(String.self)) ?? ""
                _ = try? p.decode(SkipValue.self)
                if let info = try? p.decode(SymbolInfo.self) {
                    parsed = .symbolResolved(session: session, info: info)
                } else {
                    parsed = nil
                }
            case "timescale_update":
                var p = try container.nestedUnkeyedContainer(forKey: .p)
                let session = (try? p.decode(String.self)) ?? ""
                if let wrapper = try? p.decode(TimescaleWrapper.self), let rows = wrapper.sds_1?.s {
                    var candles: [Candle] = []
                    candles.reserveCapacity(rows.count)
                    for row in rows {
                        guard let v = row.v, v.count >= 5 else { continue }
                        candles.append(Candle(
                            time: Date(timeIntervalSince1970: v[0]),
                            open: v[1], high: v[2], low: v[3], close: v[4],
                            volume: v.count > 5 ? v[5] : 0
                        ))
                    }
                    parsed = .timescaleUpdate(session: session, candles: candles)
                } else {
                    parsed = nil
                }
            case "series_completed":
                var p = try container.nestedUnkeyedContainer(forKey: .p)
                let session = (try? p.decode(String.self)) ?? ""
                parsed = .seriesCompleted(session: session)
            case "symbol_error":
                var p = try container.nestedUnkeyedContainer(forKey: .p)
                let session = (try? p.decode(String.self)) ?? ""
                parsed = .symbolError(session: session)
            case "series_error", "critical_error", "protocol_error":
                var p = try container.nestedUnkeyedContainer(forKey: .p)
                let session = (try? p.decode(String.self)) ?? ""
                var parts: [String] = []
                while !p.isAtEnd {
                    if let s = try? p.decode(String.self) {
                        parts.append(s)
                    } else if let n = try? p.decode(Double.self) {
                        parts.append(String(n))
                    } else {
                        _ = try? p.decode(SkipValue.self)
                    }
                }
                parsed = .serverError(session: session, detail: "\(method) \(parts.joined(separator: " "))")
            default:
                parsed = nil
            }
        }

        func toMessage(quoteSession: String) -> Message? {
            guard let parsed else { return nil }
            switch parsed {
            case .qsd(let session, let body):
                guard let symbol = body.n else { return nil }
                let ok = body.s != "error"
                let v = body.v
                let delta = QuoteDelta(
                    price: v?.lp,
                    change: v?.ch,
                    changePercent: v?.chp,
                    previousClose: v?.prev_close_price,
                    open: v?.open_price,
                    high: v?.high_price,
                    low: v?.low_price,
                    session: v?.current_session.map { Wire.session($0) },
                    delay: v?.update_mode.map { Wire.delay(updateMode: $0) },
                    priceScale: v?.pricescale.map { max(1, Int($0)) },
                    time: v?.lp_time,
                    extendedPrice: v?.rtc,
                    extendedChange: v?.rch,
                    extendedChangePercent: v?.rchp,
                    extendedTime: v?.rtc_time,
                    subsessions: v?.subsessions
                )
                let asset: AssetFields? = (session != quoteSession && ok && v != nil) ? AssetFields(
                    shortName: v?.short_name,
                    description: v?.description,
                    localDescription: v?.local_description,
                    language: v?.language,
                    type: v?.type,
                    typespecs: v?.typespecs,
                    exchange: v?.exchange,
                    currencyCode: v?.currency_code,
                    logoID: v?.logoid,
                    baseCurrencyLogoID: v?.baseCurrencyLogoid,
                    currencyLogoID: v?.currencyLogoid
                ) : nil
                return .qsd(session: session, symbol: symbol, ok: ok, delta: delta, asset: asset)
            case .symbolResolved(let session, let info):
                let sym = History.Symbol(
                    timeZone: info.timezone.flatMap(TimeZone.init(identifier:)) ?? .gmt,
                    aroundTheClock: History.aroundTheClock(session: info.session ?? "")
                )
                return .symbolResolved(session: session, symbol: sym)
            case .timescaleUpdate(let session, let candles):
                return .timescaleUpdate(session: session, candles: candles)
            case .seriesCompleted(let session):
                return .seriesCompleted(session: session)
            case .symbolError(let session):
                return .symbolError(session: session)
            case .serverError(let session, let detail):
                return .serverError(session: session, detail: detail)
            }
        }
    }

    private struct QSDBody: Decodable {
        let n: String?
        let s: String?
        let v: QSDValues?
    }

    private struct SubsessionEntry: Decodable {
        let id: String?
    }

    private struct QSDValues: Decodable {
        let lp: Double?
        let ch: Double?
        let chp: Double?
        let prev_close_price: Double?
        let open_price: Double?
        let high_price: Double?
        let low_price: Double?
        let lp_time: Double?
        let rtc: FieldUpdate<Double>?
        let rch: FieldUpdate<Double>?
        let rchp: FieldUpdate<Double>?
        let rtc_time: FieldUpdate<Double>?
        let current_session: String?
        let update_mode: String?
        let pricescale: Double?
        let subsessions: [String]?
        let short_name: String?
        let description: String?
        let local_description: String?
        let language: String?
        let type: String?
        let typespecs: [String]?
        let exchange: String?
        let currency_code: String?
        let logoid: String?
        let baseCurrencyLogoid: String?
        let currencyLogoid: String?

        enum CodingKeys: String, CodingKey {
            case lp, ch, chp, prev_close_price, open_price, high_price, low_price, lp_time
            case rtc, rch, rchp, rtc_time
            case current_session, update_mode, pricescale, subsessions
            case short_name, description, local_description, language, type, typespecs
            case exchange, currency_code, logoid
            case baseCurrencyLogoid = "base-currency-logoid"
            case currencyLogoid = "currency-logoid"
        }

        private static func decodeUpdate(
            _ container: KeyedDecodingContainer<CodingKeys>,
            forKey key: CodingKeys
        ) -> FieldUpdate<Double>? {
            guard container.contains(key) else { return nil }
            if (try? container.decodeNil(forKey: key)) == true { return .clear }
            if let value = try? container.decode(Double.self, forKey: key) { return .value(value) }
            return nil
        }

        // TradingView occasionally sends a field with an unexpected type (e.g. null or string);
        // decode each field permissively so one odd field never drops the whole tick.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            lp = try? c.decodeIfPresent(Double.self, forKey: .lp)
            ch = try? c.decodeIfPresent(Double.self, forKey: .ch)
            chp = try? c.decodeIfPresent(Double.self, forKey: .chp)
            prev_close_price = try? c.decodeIfPresent(Double.self, forKey: .prev_close_price)
            open_price = try? c.decodeIfPresent(Double.self, forKey: .open_price)
            high_price = try? c.decodeIfPresent(Double.self, forKey: .high_price)
            low_price = try? c.decodeIfPresent(Double.self, forKey: .low_price)
            lp_time = try? c.decodeIfPresent(Double.self, forKey: .lp_time)
            rtc = Self.decodeUpdate(c, forKey: .rtc)
            rch = Self.decodeUpdate(c, forKey: .rch)
            rchp = Self.decodeUpdate(c, forKey: .rchp)
            rtc_time = Self.decodeUpdate(c, forKey: .rtc_time)
            current_session = try? c.decodeIfPresent(String.self, forKey: .current_session)
            update_mode = try? c.decodeIfPresent(String.self, forKey: .update_mode)
            pricescale = try? c.decodeIfPresent(Double.self, forKey: .pricescale)
            subsessions = (try? c.decodeIfPresent([SubsessionEntry].self, forKey: .subsessions))?.compactMap(\.id)
            short_name = try? c.decodeIfPresent(String.self, forKey: .short_name)
            description = try? c.decodeIfPresent(String.self, forKey: .description)
            local_description = try? c.decodeIfPresent(String.self, forKey: .local_description)
            language = try? c.decodeIfPresent(String.self, forKey: .language)
            type = try? c.decodeIfPresent(String.self, forKey: .type)
            typespecs = try? c.decodeIfPresent([String].self, forKey: .typespecs)
            exchange = try? c.decodeIfPresent(String.self, forKey: .exchange)
            currency_code = try? c.decodeIfPresent(String.self, forKey: .currency_code)
            logoid = try? c.decodeIfPresent(String.self, forKey: .logoid)
            baseCurrencyLogoid = try? c.decodeIfPresent(String.self, forKey: .baseCurrencyLogoid)
            currencyLogoid = try? c.decodeIfPresent(String.self, forKey: .currencyLogoid)
        }
    }

    private struct SymbolInfo: Decodable {
        let timezone: String?
        let session: String?
    }

    private struct TimescaleWrapper: Decodable {
        struct Series: Decodable {
            struct Bar: Decodable {
                let v: [Double]?
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    v = try? c.decodeIfPresent([Double].self, forKey: .v)
                }
                enum CodingKeys: String, CodingKey { case v }
            }
            let s: [Bar]?
        }
        let sds_1: Series?
    }

    private struct SkipValue: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

extension Quote {
    /// A quote from the merged `qsd` fields of one symbol; nil until a price arrived.
    init?(fields: [String: Any]) {
        guard let price = fields["lp"] as? Double else { return nil }
        let previousClose = fields["prev_close_price"] as? Double
        // `ch`/`chp` are against the previous daily close. For 24-hour markets
        // such as crypto that bar opens at 00:00 UTC, so this is not a rolling 24 h.
        let change = fields["ch"] as? Double ?? previousClose.map { price - $0 } ?? 0
        let changePercent = fields["chp"] as? Double
            ?? previousClose.flatMap { $0 == 0 ? nil : change / $0 * 100 } ?? 0
        let session = Wire.session(fields["current_session"] as? String)
        let regularTime = fields["lp_time"] as? Double
        var extended: Quote.Extended?
        if (session == .pre || session == .post), let rtc = fields["rtc"] as? Double {
            let rtcTime = fields["rtc_time"] as? Double
            if rtcTime == nil || regularTime == nil || rtcTime! >= regularTime! {
                let ech = fields["rch"] as? Double ?? (rtc - price)
                let echp = fields["rchp"] as? Double ?? (price == 0 ? 0 : ech / price * 100)
                extended = Quote.Extended(
                    price: rtc,
                    change: ech,
                    changePercent: echp,
                    time: rtcTime.map { Date(timeIntervalSince1970: $0) },
                    session: session
                )
            }
        }
        self.init(
            price: price,
            change: change,
            changePercent: changePercent,
            previousClose: previousClose,
            open: fields["open_price"] as? Double,
            high: fields["high_price"] as? Double,
            low: fields["low_price"] as? Double,
            session: session,
            delay: Wire.delay(updateMode: fields["update_mode"] as? String),
            priceScale: (fields["pricescale"] as? Double).map { max(1, Int($0)) } ?? 100,
            time: regularTime.map { Date(timeIntervalSince1970: $0) },
            extended: extended
        )
    }
}
