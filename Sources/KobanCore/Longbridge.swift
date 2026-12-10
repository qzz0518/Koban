import AppKit
import Foundation
import Observation

/// Longbridge (长桥) OpenAPI as an optional price source for US, Hong Kong and China A-share
/// stocks: with the user's own Longbridge account, those prices come from Longbridge, real time
/// to the extent of the account's quote permissions. Names, sessions, charts and search stay on
/// TradingView. Prices are polled from `POST /quote/quotes` (proto-JSON), which also leaves the
/// account's one quote WebSocket free for the user's own tools.
///
/// The pure parts live here so they can be tested; `LongbridgeAccount` does the talking.
enum Longbridge {
    /// The most symbols one `/quote/quotes` call takes.
    static let batchLimit = 500

    /// A TradingView id as a Longbridge symbol (`NASDAQ:AAPL` → `AAPL.US`, `HKEX:700` → `700.HK`,
    /// `SSE:600519` → `600519.SH`); nil for markets Longbridge does not quote here.
    static func symbol(for id: String) -> String? {
        let parts = id.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        let suffix: String? = switch parts[0] {
        case "NASDAQ", "NYSE", "AMEX", "ARCA", "BATS", "CBOE": "US"
        case "HKEX": "HK"
        case "SSE": "SH"
        case "SZSE": "SZ"
        default: nil
        }
        return suffix.map { "\(parts[1]).\($0)" }
    }

    /// `data.secu_quote` of a `/quote/quotes` answer, by Longbridge symbol. Proto-JSON may send
    /// numbers as strings and keys in lowerCamelCase, and leaves out empty sub-quotes.
    static func snapshots(from data: Data) throws -> [String: PriceSnapshot] {
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AccountError.unreadable(OAuth.sample(data))
        }
        if let code = number(envelope["code"]), code != 0 {
            throw AccountError.server("\(Int(code)) \(envelope["message"] as? String ?? "")")
        }
        let body = envelope["data"] as? [String: Any] ?? [:]
        let list = field(body, "secu_quote") as? [[String: Any]] ?? []
        var result: [String: PriceSnapshot] = [:]
        for item in list {
            guard let symbol = field(item, "symbol") as? String,
                  let price = number(field(item, "last_done")), price > 0 else { continue }
            func leg(_ key: String) -> PriceSnapshot.Leg? {
                guard let sub = field(item, key) as? [String: Any],
                      let price = number(field(sub, "last_done")), price > 0,
                      let time = number(field(sub, "timestamp")), time > 0 else { return nil }
                return PriceSnapshot.Leg(price: price, time: time)
            }
            func positive(_ key: String) -> Double? { number(field(item, key)).flatMap { $0 > 0 ? $0 : nil } }
            result[symbol] = PriceSnapshot(
                price: price,
                previousClose: positive("prev_close"),
                open: positive("open"),
                high: positive("high"),
                low: positive("low"),
                time: number(field(item, "timestamp")) ?? 0,
                priceScale: scale(of: field(item, "last_done")),
                pre: leg("pre_market_quote"),
                post: leg("post_market_quote"),
                overnight: leg("over_night_quote")
            )
        }
        return result
    }

    /// Bar width (a `Period`: minutes, 1000 day, 3000 month) and count for each range, as for TradingView.
    static func candlePlan(_ range: ChartRange) -> (period: Int, count: Int) {
        switch range {
        case .hour: (1, 120)
        case .fourHours: (1, 300)
        case .day: (5, 300)
        case .week: (30, 400)
        case .month: (120, 400)
        case .quarter: (1000, 100)
        case .year: (1000, 400)
        case .all: (3000, 600)
        }
    }

    /// `data.candlesticks` of a `/quote/candlesticks` answer, oldest first.
    static func candles(from data: Data) throws -> [Candle] {
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AccountError.unreadable(OAuth.sample(data))
        }
        if let code = number(envelope["code"]), code != 0 {
            throw AccountError.server("\(Int(code)) \(envelope["message"] as? String ?? "")")
        }
        let list = field(envelope["data"] as? [String: Any] ?? [:], "candlesticks") as? [[String: Any]] ?? []
        return list.compactMap { bar in
            guard let time = number(field(bar, "timestamp")), let open = number(field(bar, "open")),
                  let high = number(field(bar, "high")), let low = number(field(bar, "low")),
                  let close = number(field(bar, "close")), close > 0 else { return nil }
            return Candle(time: Date(timeIntervalSince1970: time), open: open, high: high, low: low, close: close,
                          volume: number(field(bar, "volume")) ?? 0)
        }.sorted { $0.time < $1.time }
    }

    private static func field(_ object: [String: Any], _ snake: String) -> Any? {
        if let value = object[snake] { return value }
        let parts = snake.split(separator: "_")
        let camel = parts.enumerated().map { $0.offset == 0 ? String($0.element) : $0.element.capitalized }.joined()
        return object[camel]
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber: number.doubleValue
        case let text as String: Double(text)
        default: nil
        }
    }

    /// `"338.000"` → 1000; at least 100 (two decimals).
    private static func scale(of value: Any?) -> Int {
        guard let text = value as? String, let dot = text.firstIndex(of: ".") else { return 100 }
        let decimals = text[text.index(after: dot)...].count
        return Int(pow(10, Double(min(max(decimals, 2), 6))))
    }
}

/// The optional link to the user's Longbridge account. Sign-in is the RFC 8252 desktop flow,
/// as for TradingView: discover the authorization server, register a public client for a loopback
/// redirect on a free port, open the consent page, take the code on 127.0.0.1. No scope is asked
/// for: market data needs none. Tokens live in the login keychain.
@MainActor
@Observable
public final class LongbridgeAccount {
    public enum State: Equatable, Sendable { case signedOut, signingIn, signedIn }

    public private(set) var state: State = .signedOut
    /// The last problem getting quotes, for Settings; nil while they arrive.
    public internal(set) var problem: String?
    /// How many tracked symbols Longbridge prices right now.
    public internal(set) var covered = 0

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var pending: LoopbackCallback?
    @ObservationIgnored private var isPreview = false
    /// One refresh at a time: a refresh token may be single use, and the losers of a race would sign out.
    @ObservationIgnored private var refreshing: Task<OAuth.Tokens, Error>?
    /// Chart requests run one after another, inside Longbridge's limit of 5 concurrent requests.
    @ObservationIgnored private var lastCandles: Task<Void, Never>?
    @ObservationIgnored private static let store = KeychainItem<OAuth.Tokens>(service: "dev.koban.Koban.longbridge", account: "oauth")
    /// `.cn` serves mainland China faster; both take the same tokens (credentials from the US data center excepted).
    @ObservationIgnored private static var probedHost: String?

    /// Reads only `UserDefaults`: the keychain is touched when a call needs the tokens.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.bool(forKey: "longbridge.signedIn") { state = .signedIn }
    }

    public static func preview() -> LongbridgeAccount {
        let account = LongbridgeAccount(defaults: UserDefaults(suiteName: "koban.preview.longbridge") ?? .standard)
        account.isPreview = true
        return account
    }

    /// Opens the browser at Longbridge's consent page and finishes the exchange.
    public func signIn() async throws {
        guard !isPreview else { state = .signedIn; return }
        let before = state
        state = .signingIn
        do {
            pending?.stop()
            let host = await Self.host()
            let (metadata, _) = try await HTTP.session.data(from: URL(string: "https://\(host)/.well-known/oauth-authorization-server")!)
            guard let server = try? JSONDecoder().decode(OAuth.Server.self, from: metadata) else {
                throw AccountError.unreadable(OAuth.sample(metadata))
            }
            let callback = try LoopbackCallback()
            pending = callback
            let redirect = "http://127.0.0.1:\(try await callback.start())/callback"
            let registered = try await OAuth.post(server.registrationEndpoint, body: try JSONSerialization.data(withJSONObject: [
                "client_name": "Koban",
                "redirect_uris": [redirect],
                "grant_types": ["authorization_code", "refresh_token"],
                "response_types": ["code"],
                "token_endpoint_auth_method": "none",
            ]), type: "application/json")
            guard let clientID = (try? JSONSerialization.jsonObject(with: registered) as? [String: Any])?["client_id"] as? String else {
                throw AccountError.unreadable(OAuth.sample(registered))
            }
            let verifier = OAuth.randomToken(), stateToken = OAuth.randomToken()
            try Task.checkCancellation()
            NSWorkspace.shared.open(OAuth.authorizeURL(server, clientID: clientID, redirect: redirect, verifier: verifier,
                                                       state: stateToken, scope: "", resource: nil))
            let code = try OAuth.code(fromCallback: try await callback.callback(timeout: 300), state: stateToken)
            let data = try await OAuth.post(server.tokenEndpoint, body: OAuth.form([
                ("client_id", clientID), ("grant_type", "authorization_code"), ("code", code),
                ("code_verifier", verifier), ("redirect_uri", redirect),
            ]), type: "application/x-www-form-urlencoded")
            Self.store.write(try OAuth.tokens(from: data, previous: nil, clientID: clientID, server: server))
            defaults.set(true, forKey: "longbridge.signedIn")
            problem = nil
            state = .signedIn
        } catch {
            pending?.stop()
            state = before == .signedIn ? .signedIn : .signedOut
            pending = nil
            throw error
        }
        pending = nil
    }

    /// Gives up a sign-in waiting for the browser.
    public func cancelSignIn() {
        pending?.stop()
    }

    public func signOut() {
        pending?.stop()
        pending = nil
        if !isPreview, let tokens = Self.store.read(), let endpoint = tokens.server.revocationEndpoint {
            // Best effort: the local copy is gone either way.
            let body = OAuth.form([("token", tokens.refresh ?? tokens.access), ("client_id", tokens.clientID)])
            Task { _ = try? await OAuth.post(endpoint, body: body, type: "application/x-www-form-urlencoded") }
        }
        markSignedOut()
    }

    private func markSignedOut(_ reason: String? = nil) {
        if !isPreview { Self.store.delete() }
        defaults.removeObject(forKey: "longbridge.signedIn")
        state = .signedOut
        problem = reason
        covered = 0
    }

    /// An error as Settings shows it, in Longbridge's name (`AccountError` speaks for TradingView).
    public static func describe(_ error: Error) -> String {
        switch error as? AccountError {
        case .denied(let message), .server(let message), .unreadable(let message): L10n.format("长桥返回了错误：%@", message)
        case .expired, .notSignedIn, .unauthorized: L10n.text("长桥登录已失效，请重新登录。")
        case .timedOut: L10n.text("等待长桥登录超时，请重试。")
        case .cancelled: L10n.text("长桥登录已取消。")
        case .rateLimited: L10n.text("长桥请求太频繁，稍后自动重试。")
        default: error.localizedDescription
        }
    }

    /// Snapshots for up to `Longbridge.batchLimit` Longbridge symbols. An expired sign-in that
    /// cannot be refreshed signs out and throws `AccountError.expired`.
    func quotes(_ symbols: [String]) async throws -> [String: PriceSnapshot] {
        try Longbridge.snapshots(from: await post("/quote/quotes", ["symbol": symbols]))
    }

    /// History for one chart from `/quote/candlesticks`, cut to `range`.
    func candles(_ symbol: String, range: ChartRange, extendedHours: Bool, zone: TimeZone) async throws -> [Candle] {
        let previous = lastCandles
        let task = Task {
            await previous?.value
            return try await self.fetchCandles(symbol, range: range, extendedHours: extendedHours, zone: zone)
        }
        lastCandles = Task { _ = try? await task.value }
        return try await task.value
    }

    private func fetchCandles(_ symbol: String, range: ChartRange, extendedHours: Bool, zone: TimeZone) async throws -> [Candle] {
        let (period, count) = Longbridge.candlePlan(range)
        let data = try await post("/quote/candlesticks", [
            "symbol": symbol, "period": period, "count": count, "adjust_type": 1,
            "trade_session": extendedHours && range.isIntraday ? 100 : 0,
        ])
        return History.trim(try Longbridge.candles(from: data), range: range, symbol: .init(timeZone: zone, aroundTheClock: false))
    }

    /// An authenticated POST of a proto-JSON body; refreshes the sign-in once on a 401.
    private func post(_ path: String, _ body: [String: Any]) async throws -> Data {
        var tokens = try await freshTokens()
        for attempt in 0..<2 {
            let host = tokens.access.hasPrefix("us_") ? "openapi.longbridge.com" : await Self.host()
            var request = URLRequest(url: URL(string: "https://\(host)\(path)")!, timeoutInterval: 15)
            request.httpMethod = "POST"
            request.setValue("Bearer \(tokens.access)", forHTTPHeaderField: "Authorization")
            request.setValue(tokens.clientID, forHTTPHeaderField: "X-Api-Key")
            request.setValue(String(Int(Date().timeIntervalSince1970)), forHTTPHeaderField: "X-Timestamp")
            request.setValue(tokens.access.hasPrefix("us_") ? "us" : "ap", forHTTPHeaderField: "x-dc-region")
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await HTTP.session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, attempt == 0 {
                tokens = try await freshTokens(force: true)
                continue
            }
            if status == 401 {
                // Also what an account without OpenAPI access gets: keep Longbridge's own words.
                markSignedOut(L10n.format("长桥拒绝了登录凭证：%@", OAuth.sample(data)))
                throw AccountError.expired
            }
            if status == 429 { throw AccountError.rateLimited }
            guard status == 200 else { throw AccountError.server("HTTP \(status) \(OAuth.sample(data))") }
            return data
        }
        throw AccountError.expired
    }

    /// The tokens, refreshed first when they expire within five minutes (or when `force`d).
    private func freshTokens(force: Bool = false) async throws -> OAuth.Tokens {
        guard let tokens = Self.store.read() else {
            markSignedOut()
            throw AccountError.notSignedIn
        }
        guard force || tokens.expires.map({ $0.timeIntervalSinceNow < 300 }) == true else { return tokens }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await self.refresh(tokens) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func refresh(_ tokens: OAuth.Tokens) async throws -> OAuth.Tokens {
        guard let refresh = tokens.refresh else {
            markSignedOut(Self.describe(AccountError.expired))
            throw AccountError.expired
        }
        do {
            let data = try await OAuth.post(tokens.server.tokenEndpoint, body: OAuth.form([
                ("client_id", tokens.clientID), ("grant_type", "refresh_token"), ("refresh_token", refresh),
            ]), type: "application/x-www-form-urlencoded")
            let fresh = try OAuth.tokens(from: data, previous: tokens, clientID: tokens.clientID, server: tokens.server)
            Self.store.write(fresh)
            return fresh
        } catch AccountError.denied {
            markSignedOut(Self.describe(AccountError.expired))
            throw AccountError.expired
        }
    }

    /// `openapi.longbridge.cn` when Longbridge's probe says mainland China (as its SDK decides), else `.com`.
    private static func host() async -> String {
        if let probedHost { return probedHost }
        var request = URLRequest(url: URL(string: "https://geotest.lbkrs.com")!, timeoutInterval: 3)
        request.httpMethod = "GET"
        let status = ((try? await HTTP.session.data(for: request))?.1 as? HTTPURLResponse)?.statusCode ?? 0
        let host = (200..<300).contains(status) ? "openapi.longbridge.cn" : "openapi.longbridge.com"
        probedHost = host
        return host
    }
}
