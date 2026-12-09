import AppKit
import Foundation
import Observation

/// The optional link to the user's own TradingView account, through
/// TradingView's official MCP server (`https://mcp.tradingview.com/mcp`,
/// OAuth 2.1). Koban works fully without it; signing in only adds the user's
/// TradingView watchlists as a source of assets.
///
/// TradingView counts every call against a small daily allowance (10 a day on
/// the lowest paid plan), so nothing here runs on a timer: one call when the
/// user asks for their lists, one more per list they open.
///
/// Sign-in is the RFC 8252 desktop flow: discover the authorization server from
/// the MCP URL, register a public client for a loopback redirect on a free
/// port, open the consent page in the browser, and take the code on
/// 127.0.0.1. Tokens live in the login keychain; the lists in `UserDefaults`.
@MainActor
@Observable
public final class TradingViewAccount {
    public enum State: Equatable, Sendable {
        case signedOut
        case signingIn
        case signedIn
    }

    public struct Watchlist: Identifiable, Hashable, Codable, Sendable {
        public var id: String
        public var name: String
        /// TradingView symbols (`EXCHANGE:TICKER`); nil until `load` fetched them.
        public var symbols: [String]?

        public init(id: String, name: String, symbols: [String]? = nil) {
            self.id = id
            self.name = name
            self.symbols = symbols
        }
    }

    public private(set) var state: State = .signedOut
    /// The user's watchlists as of `lastSynced`, kept across launches.
    public private(set) var watchlists: [Watchlist] = [] { didSet { save() } }
    public private(set) var lastSynced: Date? { didSet { save() } }

    static let mcpURL = URL(string: "https://mcp.tradingview.com/mcp")!
    private static let scope = "mcp:read mcp:tools"
    private static let protocolVersion = "2025-06-18"

    @ObservationIgnored private let defaults: UserDefaults
    /// The canned account never touches the keychain or the network.
    @ObservationIgnored private var isPreview = false
    @ObservationIgnored private var pending: LoopbackCallback?
    @ObservationIgnored private var requestID = 0

    /// Reads only `UserDefaults`: the keychain is touched when a call needs the tokens, never at launch.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.bool(forKey: "tradingview.signedIn") { state = .signedIn }
        watchlists = defaults.data(forKey: "tradingview.watchlists")
            .flatMap { try? JSONDecoder().decode([Watchlist].self, from: $0) } ?? []
        lastSynced = defaults.object(forKey: "tradingview.lastSynced") as? Date
    }

    /// Opens the browser for TradingView's consent page and finishes the OAuth
    /// exchange. Throws if the user cancels or TradingView refuses.
    public func signIn() async throws {
        guard !isPreview else { state = .signedIn; return }
        let before = state
        state = .signingIn
        do {
            let attempt = try await prepareSignIn()
            try Task.checkCancellation()
            NSWorkspace.shared.open(attempt.url)
            let target = try await attempt.callback.callback(timeout: 300)
            let code = try OAuth.code(fromCallback: target, state: attempt.state)
            let data = try await post(attempt.server.tokenEndpoint, form: [
                ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", attempt.redirect),
                ("client_id", attempt.clientID), ("code_verifier", attempt.verifier), ("resource", Self.mcpURL.absoluteString),
            ])
            TokenStore.write(try OAuth.tokens(from: data, previous: nil, clientID: attempt.clientID, server: attempt.server))
            defaults.set(true, forKey: "tradingview.signedIn")
            state = .signedIn
        } catch {
            pending?.stop()
            state = before == .signedIn ? .signedIn : .signedOut
            throw error
        }
        pending = nil
    }

    /// Gives up a sign-in that is waiting for the browser. Cancelling the task alone does not end that wait.
    public func cancelSignIn() {
        pending?.stop()
    }

    /// Forgets the tokens and the cached watchlists.
    public func signOut() {
        guard !isPreview else {
            state = .signedOut
            watchlists = []
            lastSynced = nil
            return
        }
        pending?.stop()
        pending = nil
        if let tokens = TokenStore.read(), let endpoint = tokens.server.revocationEndpoint {
            // Best effort: the local copy is gone either way.
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = OAuth.form([("token", tokens.refresh ?? tokens.access), ("client_id", tokens.clientID)])
            Task { _ = try? await URLSession.shared.data(for: request) }
        }
        TokenStore.delete()
        defaults.removeObject(forKey: "tradingview.signedIn")
        state = .signedOut
        watchlists = []
        lastSynced = nil
    }

    /// Fetches the names of the user's watchlists. One call against the allowance.
    public func refreshLists() async throws {
        guard !isPreview else { lastSynced = Date(); return }
        let payload = try await callTool("list_watchlists", arguments: [:])
        guard let lists = MCP.watchlists(in: payload) else { throw AccountError.unreadable(Self.sample(payload)) }
        // Keep symbols already loaded for lists that did not come with their own.
        let known = Dictionary(watchlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        watchlists = lists.map { list in
            var list = list
            if list.symbols == nil { list.symbols = known[list.id]?.symbols }
            return list
        }
        lastSynced = Date()
    }

    /// Fetches the symbols of one watchlist. One call against the allowance.
    public func load(_ id: Watchlist.ID) async throws {
        guard !isPreview else {
            if let index = watchlists.firstIndex(where: { $0.id == id }), watchlists[index].symbols == nil {
                watchlists[index].symbols = ["BINANCE:BTCUSDT", "BINANCE:ETHUSDT", "CRYPTO:SOLUSD"]
            }
            return
        }
        let payload = try await callTool("get_watchlist", arguments: ["watchlist_id": id])
        guard let symbols = MCP.symbols(in: payload) else { throw AccountError.unreadable(Self.sample(payload)) }
        let name = MCP.watchlists(in: payload)?.first?.name
        if let index = watchlists.firstIndex(where: { $0.id == id }) {
            watchlists[index].symbols = symbols
        } else {
            watchlists.append(Watchlist(id: id, name: name ?? id, symbols: symbols))
        }
        lastSynced = Date()
    }

    /// A signed-in account with canned lists, for building the interface.
    public static func preview() -> TradingViewAccount {
        let account = TradingViewAccount(defaults: UserDefaults(suiteName: "dev.koban.preview") ?? .standard)
        account.isPreview = true
        account.state = .signedIn
        account.lastSynced = Date().addingTimeInterval(-3600)
        account.watchlists = [
            Watchlist(id: "1", name: "Watchlist", symbols: ["NASDAQ:AAPL", "NASDAQ:NVDA", "TSE:7203", "BINANCE:SOLUSDT", "FX_IDC:EURJPY", "TVC:NI225"]),
            Watchlist(id: "2", name: "Crypto"),
        ]
        return account
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(watchlists), forKey: "tradingview.watchlists")
        defaults.set(lastSynced, forKey: "tradingview.lastSynced")
    }

    // MARK: - OAuth

    struct SignInAttempt {
        var server: OAuth.Server
        var callback: LoopbackCallback
        var redirect: String
        var clientID: String
        var verifier: String
        var state: String
        var url: URL
    }

    /// Everything up to opening the browser: discovery, a listening loopback
    /// port, a client registered for it, and the consent URL.
    func prepareSignIn() async throws -> SignInAttempt {
        pending?.stop()
        let server = try await discover()
        let callback = try LoopbackCallback()
        pending = callback
        let port = try await callback.start()
        let redirect = "http://127.0.0.1:\(port)/callback"
        let registration = try JSONSerialization.data(withJSONObject: [
            "client_name": "Koban",
            "redirect_uris": [redirect],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
            "scope": Self.scope,
        ])
        let registered = try await post(server.registrationEndpoint, json: registration)
        guard let clientID = (try? JSONSerialization.jsonObject(with: registered) as? [String: Any])?["client_id"] as? String else {
            throw AccountError.unreadable(OAuth.sample(registered))
        }
        let verifier = OAuth.randomToken(), state = OAuth.randomToken()
        let url = OAuth.authorizeURL(server, clientID: clientID, redirect: redirect, verifier: verifier, state: state,
                                     scope: Self.scope, resource: Self.mcpURL.absoluteString)
        return SignInAttempt(server: server, callback: callback, redirect: redirect, clientID: clientID,
                             verifier: verifier, state: state, url: url)
    }

    /// RFC 9728 then RFC 8414: the MCP URL names its authorization server, which describes itself.
    private func discover() async throws -> OAuth.Server {
        let resource = URL(string: "https://\(Self.mcpURL.host!)/.well-known/oauth-protected-resource\(Self.mcpURL.path)")!
        let (metadata, _) = try await URLSession.shared.data(from: resource)
        guard let issuer = ((try? JSONSerialization.jsonObject(with: metadata) as? [String: Any])?["authorization_servers"] as? [String])?.first,
              let issuerURL = URL(string: issuer) else {
            throw AccountError.unreadable(OAuth.sample(metadata))
        }
        let (data, _) = try await URLSession.shared.data(from: issuerURL.appending(path: ".well-known/oauth-authorization-server"))
        do {
            return try JSONDecoder().decode(OAuth.Server.self, from: data)
        } catch {
            throw AccountError.unreadable(OAuth.sample(data))
        }
    }

    /// Fresh tokens, refreshed first when they are about to expire.
    private func tokens(forceRefresh: Bool = false) async throws -> OAuth.Tokens {
        guard let tokens = TokenStore.read() else {
            markSignedOut()
            throw AccountError.notSignedIn
        }
        let expiring = tokens.expires.map { $0.timeIntervalSinceNow < 60 } ?? false
        guard forceRefresh || expiring else { return tokens }
        guard let refresh = tokens.refresh else {
            markSignedOut()
            throw AccountError.expired
        }
        let data: Data
        do {
            data = try await post(tokens.server.tokenEndpoint, form: [
                ("grant_type", "refresh_token"), ("refresh_token", refresh),
                ("client_id", tokens.clientID), ("resource", Self.mcpURL.absoluteString),
            ])
        } catch AccountError.denied {
            markSignedOut()
            throw AccountError.expired
        }
        let fresh = try OAuth.tokens(from: data, previous: tokens, clientID: tokens.clientID, server: tokens.server)
        TokenStore.write(fresh)
        return fresh
    }

    private func markSignedOut() {
        TokenStore.delete()
        defaults.removeObject(forKey: "tradingview.signedIn")
        state = .signedOut
    }

    // MARK: - MCP

    /// `initialize`, `notifications/initialized`, then one `tools/call`. Only the
    /// tool call counts against TradingView's allowance. A 401 refreshes the
    /// tokens once and starts over.
    private func callTool(_ name: String, arguments: [String: Any]) async throws -> Any {
        do {
            return try await callTool(name, arguments: arguments, tokens: try await tokens())
        } catch AccountError.unauthorized {
            do {
                return try await callTool(name, arguments: arguments, tokens: try await tokens(forceRefresh: true))
            } catch AccountError.unauthorized {
                markSignedOut()
                throw AccountError.expired
            }
        }
    }

    private func callTool(_ name: String, arguments: [String: Any], tokens: OAuth.Tokens) async throws -> Any {
        var session: String?
        var version = Self.protocolVersion
        let initialize = try await rpc("initialize", params: [
            "protocolVersion": version,
            "capabilities": [String: Any](),
            "clientInfo": ["name": "Koban", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"],
        ], tokens: tokens, session: &session, version: version)
        version = (initialize["result"] as? [String: Any])?["protocolVersion"] as? String ?? version
        _ = try await rpc("notifications/initialized", params: nil, tokens: tokens, session: &session, version: version)
        let reply = try await rpc("tools/call", params: ["name": name, "arguments": arguments], tokens: tokens, session: &session, version: version)
        return try MCP.toolPayload(reply)
    }

    /// One JSON-RPC exchange. Notifications have no id and no answer to read.
    private func rpc(_ method: String, params: [String: Any]?, tokens: OAuth.Tokens, session: inout String?, version: String) async throws -> [String: Any] {
        var id: Int?
        if !method.hasPrefix("notifications/") {
            requestID += 1
            id = requestID
        }
        var request = URLRequest(url: Self.mcpURL, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(tokens.access)", forHTTPHeaderField: "Authorization")
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        if let session { request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
        request.httpBody = MCP.body(id: id, method: method, params: params)
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        if let header = http?.value(forHTTPHeaderField: "Mcp-Session-Id") { session = header }
        switch http?.statusCode ?? 0 {
        case 200..<300: break
        case 401: throw AccountError.unauthorized
        case 429: throw AccountError.rateLimited
        case let status: throw AccountError.classify("HTTP \(status) \(OAuth.sample(data))")
        }
        guard let id else { return [:] }
        return try MCP.message(from: data, contentType: http?.value(forHTTPHeaderField: "Content-Type"), id: id)
    }

    // MARK: - HTTP

    private func post(_ url: URL, form fields: [(String, String)]) async throws -> Data {
        try await post(url, body: OAuth.form(fields), type: "application/x-www-form-urlencoded")
    }

    private func post(_ url: URL, json: Data) async throws -> Data {
        try await post(url, body: json, type: "application/json")
    }

    private func post(_ url: URL, body: Data, type: String) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            // OAuth endpoints explain themselves in `error` / `error_description`.
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let error = object["error"] as? String {
                throw AccountError.denied(object["error_description"] as? String ?? error)
            }
            throw AccountError.classify("HTTP \(status) \(OAuth.sample(data))")
        }
        return data
    }

    private static func sample(_ payload: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("\(payload)".utf8)
        return OAuth.sample(data)
    }
}

/// Why talking to the TradingView account failed, worded for the user.
public enum AccountError: LocalizedError, Equatable, Sendable {
    /// The sign-in was abandoned or replaced by another.
    case cancelled
    /// Nobody came back from the browser within five minutes.
    case timedOut
    /// TradingView or the user declined, with TradingView's reason.
    case denied(String)
    case notSignedIn
    /// The sign-in no longer works and has to be done again.
    case expired
    /// Today's allowance of MCP calls is used up.
    case rateLimited
    /// The TradingView plan does not include MCP access.
    case planRequired
    /// Something else TradingView reported.
    case server(String)
    /// An answer Koban could not read; carries the start of it.
    case unreadable(String)
    /// Internal: the access token was refused. Refreshed before it reaches the caller.
    case unauthorized

    public var errorDescription: String? {
        switch self {
        case .cancelled: L10n.text("TradingView 登录已取消。")
        case .timedOut: L10n.text("等待 TradingView 登录超时，请重试。")
        case .denied(let reason): L10n.format("TradingView 拒绝了授权：%@", reason)
        case .notSignedIn: L10n.text("还没有登录 TradingView。")
        case .expired, .unauthorized: L10n.text("TradingView 登录已失效，请重新登录。")
        case .rateLimited: L10n.text("今天的 TradingView 调用次数已用完，请明天再试。")
        case .planRequired: L10n.text("你的 TradingView 订阅不包含这项功能。")
        case .server(let message): L10n.format("TradingView 返回了错误：%@", message)
        case .unreadable(let sample): L10n.format("无法读取 TradingView 的回复：%@", sample)
        }
    }

    /// Sorts a free-text failure into the cases the user can act on.
    static func classify(_ message: String) -> AccountError {
        let text = message.lowercased()
        if ["rate limit", "rate-limit", "too many", "quota", "limit exceeded", "daily limit", "usage limit"].contains(where: text.contains) {
            return .rateLimited
        }
        if ["subscription", "upgrade", "paid plan", "your plan", "not available on"].contains(where: text.contains) {
            return .planRequired
        }
        return .server(OAuth.sample(message))
    }
}
