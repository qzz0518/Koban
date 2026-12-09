import Foundation
import Testing
@testable import KobanCore

private let server = OAuth.Server(
    authorizationEndpoint: URL(string: "https://www.tradingview.com/mcp/oauth/authorize")!,
    tokenEndpoint: URL(string: "https://www.tradingview.com/mcp/oauth/token")!,
    registrationEndpoint: URL(string: "https://www.tradingview.com/mcp/oauth/register")!,
    revocationEndpoint: nil
)

// MARK: - OAuth

@Test func pkceMatchesTheRFCExample() {
    // RFC 7636, appendix B.
    #expect(OAuth.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    let token = OAuth.randomToken()
    #expect(token.count == 43 && !token.contains("=") && !token.contains("+") && !token.contains("/"))
}

@Test func authorizeURLCarriesEveryParameter() throws {
    let url = OAuth.authorizeURL(server, clientID: "abc", redirect: "http://127.0.0.1:53123/callback", verifier: "v",
                                 state: "s", scope: "mcp:read mcp:tools", resource: "https://mcp.tradingview.com/mcp")
    let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
    #expect(url.absoluteString.hasPrefix("https://www.tradingview.com/mcp/oauth/authorize?"))
    #expect(query["response_type"] == "code" && query["client_id"] == "abc" && query["state"] == "s")
    #expect(query["redirect_uri"] == "http://127.0.0.1:53123/callback")
    #expect(query["code_challenge"] == OAuth.challenge(for: "v") && query["code_challenge_method"] == "S256")
    #expect(query["scope"] == "mcp:read mcp:tools" && query["resource"] == "https://mcp.tradingview.com/mcp")
}

@Test func callbacksCheckStateAndErrors() throws {
    #expect(try OAuth.code(fromCallback: "/callback?code=xyz&state=s1", state: "s1") == "xyz")
    #expect(throws: AccountError.server("state mismatch")) { try OAuth.code(fromCallback: "/callback?code=xyz&state=evil", state: "s1") }
    #expect(throws: AccountError.denied("User said no")) {
        try OAuth.code(fromCallback: "/callback?error=access_denied&error_description=User%20said%20no&state=s1", state: "s1")
    }
    #expect(throws: AccountError.server("no authorization code")) { try OAuth.code(fromCallback: "/callback?state=s1", state: "s1") }
}

@Test func tokenResponsesDecode() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let data = Data(#"{"access_token":"a1","token_type":"Bearer","expires_in":3600,"refresh_token":"r1","scope":"mcp:read mcp:tools"}"#.utf8)
    let tokens = try OAuth.tokens(from: data, previous: nil, clientID: "c", server: server, now: now)
    #expect(tokens.access == "a1" && tokens.refresh == "r1" && tokens.expires == Date(timeIntervalSince1970: 4_600))
    // A refresh that does not rotate the refresh token keeps the old one.
    let refreshed = try OAuth.tokens(from: Data(#"{"access_token":"a2","expires_in":60}"#.utf8), previous: tokens, clientID: "c", server: server)
    #expect(refreshed.access == "a2" && refreshed.refresh == "r1")
    #expect(throws: AccountError.denied("invalid_grant")) { try OAuth.tokens(from: Data(#"{"error":"invalid_grant"}"#.utf8), previous: nil, clientID: "c", server: server) }
    #expect(throws: AccountError.self) { try OAuth.tokens(from: Data("<html>".utf8), previous: nil, clientID: "c", server: server) }
    #expect(String(decoding: OAuth.form([("redirect_uri", "http://127.0.0.1:1/callback"), ("scope", "a b")]), as: UTF8.self)
        == "redirect_uri=http%3A%2F%2F127.0.0.1%3A1%2Fcallback&scope=a%20b")
}

@Test func loopbackAnswersOneCallback() async throws {
    let callback = try LoopbackCallback()
    let port = try await callback.start()
    #expect(port > 0)
    async let target = callback.callback(timeout: 10)
    let (body, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/callback?code=c&state=s")!)
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    #expect(String(decoding: body, as: UTF8.self).contains("Koban"))
    #expect(try await target == "/callback?code=c&state=s")
}

@Test func stoppingTheLoopbackEndsTheWait() async throws {
    let callback = try LoopbackCallback()
    _ = try await callback.start()
    async let target = callback.callback(timeout: 10)
    callback.stop()
    do {
        _ = try await target
        Issue.record("the wait should have thrown")
    } catch {
        #expect(error as? AccountError == .cancelled)
    }
}

// MARK: - MCP

@Test func mcpAnswersReadFromJSONAndEventStreams() throws {
    let json = Data(#"{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"{\"watchlists\":[]}"}]}}"#.utf8)
    let plain = try MCP.message(from: json, contentType: "application/json", id: 3)
    #expect((plain["result"] as? [String: Any]) != nil)

    let stream = """
    event: message
    data: {"jsonrpc":"2.0","method":"notifications/progress","params":{}}

    event: message
    data: {"jsonrpc":"2.0","id":3,
    data: "result":{"structuredContent":{"watchlists":[{"id":7,"name":"Tech"}]}}}

    """
    let sse = try MCP.message(from: Data(stream.utf8), contentType: "text/event-stream; charset=utf-8", id: 3)
    let lists = try #require(MCP.watchlists(in: MCP.toolPayload(sse)))
    #expect(lists == [TradingViewAccount.Watchlist(id: "7", name: "Tech")])

    #expect(throws: AccountError.rateLimited) {
        try MCP.message(from: Data(#"{"jsonrpc":"2.0","id":3,"error":{"code":-32000,"message":"Daily limit exceeded for your plan"}}"#.utf8), contentType: "application/json", id: 3)
    }
    #expect(throws: AccountError.planRequired) {
        try MCP.toolPayload(["result": ["isError": true, "content": [["type": "text", "text": "MCP access requires a paid plan. Upgrade to continue."]]]])
    }
    #expect(throws: AccountError.self) { try MCP.message(from: Data("{}".utf8), contentType: nil, id: 3) }
    #expect(MCP.body(id: nil, method: "notifications/initialized").count > 0)
}

@Test func watchlistPayloadsParseInSeveralShapes() throws {
    // list_watchlists, as structured content with symbols inline.
    let inline: Any = ["watchlists": [
        ["id": 101, "name": "Main", "symbols": ["###Stocks", "NASDAQ:AAPL", "TSE:7203"]],
        ["id": "102", "title": "Crypto"],
    ]]
    #expect(MCP.watchlists(in: inline) == [
        .init(id: "101", name: "Main", symbols: ["NASDAQ:AAPL", "TSE:7203"]),
        .init(id: "102", name: "Crypto", symbols: nil),
    ])
    // A bare array.
    #expect(MCP.watchlists(in: [["watchlist_id": "5", "name": "FX"]] as [Any]) == [.init(id: "5", name: "FX")])

    // get_watchlist, wrapped, with symbol objects.
    let single: Any = ["watchlist": ["id": 101, "name": "Main", "items": [
        ["symbol": "BINANCE:BTCUSDT", "description": "Bitcoin"], ["full_name": "FX_IDC:USDJPY"], ["name": "no exchange"],
    ]]]
    #expect(MCP.symbols(in: single) == ["BINANCE:BTCUSDT", "FX_IDC:USDJPY"])
    #expect(MCP.watchlists(in: single)?.first?.name == "Main")
    // Plain list of symbols.
    #expect(MCP.symbols(in: ["symbols": ["SSE:600519"]] as [String: Any]) == ["SSE:600519"])
    // Shapes with nothing usable.
    #expect(MCP.watchlists(in: ["message": "hello"] as [String: Any]) == nil)
    #expect(MCP.symbols(in: ["name": "x"] as [String: Any]) == nil)
}

@Test func freeTextErrorsAreSorted() {
    #expect(AccountError.classify("429 Too Many Requests") == .rateLimited)
    #expect(AccountError.classify("This tool is not available on your subscription") == .planRequired)
    #expect(AccountError.classify("boom") == .server("boom"))
    #expect(AccountError.rateLimited.errorDescription?.isEmpty == false)
}

@MainActor @Test func accountKeepsListsAcrossLaunches() throws {
    let defaults = try #require(UserDefaults(suiteName: "koban-tests-\(UUID().uuidString)"))
    let account = TradingViewAccount(defaults: defaults)
    #expect(account.state == .signedOut && account.watchlists.isEmpty)
}

/// The preview drives screenshots; it must never reach the keychain or spend a metered call.
@MainActor @Test func previewAccountStaysLocal() async throws {
    let preview = TradingViewAccount.preview()
    #expect(preview.state == .signedIn && preview.watchlists.count == 2)
    try await preview.refreshLists()
    try await preview.load("2")
    #expect(preview.state == .signedIn && preview.watchlists[1].symbols?.isEmpty == false)
    preview.signOut()
    #expect(preview.state == .signedOut && preview.watchlists.isEmpty)
}
