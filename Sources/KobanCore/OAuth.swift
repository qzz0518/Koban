import CryptoKit
import Foundation
import Network
import Security

/// OAuth 2.1 for a public desktop client: PKCE (S256), a loopback redirect
/// (RFC 8252) and resource indicators (RFC 8707). The pure parts are here so
/// they can be tested; `TradingViewAccount` does the talking.
enum OAuth {
    /// The authorization server's endpoints, as RFC 8414 metadata names them.
    struct Server: Codable, Sendable, Equatable {
        var authorizationEndpoint: URL
        var tokenEndpoint: URL
        var registrationEndpoint: URL
        var revocationEndpoint: URL?

        enum CodingKeys: String, CodingKey {
            case authorizationEndpoint = "authorization_endpoint"
            case tokenEndpoint = "token_endpoint"
            case registrationEndpoint = "registration_endpoint"
            case revocationEndpoint = "revocation_endpoint"
        }
    }

    /// What the Keychain keeps: the tokens, and the client and endpoints they belong to.
    struct Tokens: Codable, Sendable, Equatable {
        var access: String
        var refresh: String?
        var expires: Date?
        var clientID: String
        var server: Server
    }

    /// 32 random bytes, base64url: a PKCE verifier, also good as a `state`.
    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            for i in bytes.indices { bytes[i] = UInt8.random(in: .min ... .max) }
        }
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func authorizeURL(
        _ server: Server, clientID: String, redirect: String, verifier: String, state: String,
        scope: String, resource: String?
    ) -> URL {
        var components = URLComponents(url: server.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "code_challenge", value: challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: scope),
        ] + (resource.map { [URLQueryItem(name: "resource", value: $0)] } ?? [])
        return components.url!
    }

    /// The authorization code from the redirect's request target
    /// (`/callback?code=…&state=…`), after checking `state`.
    static func code(fromCallback target: String, state: String) throws -> String {
        let items = URLComponents(string: target)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            throw AccountError.denied(value("error_description") ?? error)
        }
        guard value("state") == state else { throw AccountError.server("state mismatch") }
        guard let code = value("code"), !code.isEmpty else { throw AccountError.server("no authorization code") }
        return code
    }

    /// An `application/x-www-form-urlencoded` body.
    static func form(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&").utf8)
    }

    /// A token endpoint answer. A refresh may omit `refresh_token`, which then stays as it was.
    static func tokens(from data: Data, previous: Tokens?, clientID: String, server: Server, now: Date = Date()) throws -> Tokens {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AccountError.unreadable(sample(data))
        }
        if let error = object["error"] as? String {
            throw AccountError.denied(object["error_description"] as? String ?? error)
        }
        guard let access = object["access_token"] as? String else { throw AccountError.unreadable(sample(data)) }
        return Tokens(
            access: access,
            refresh: object["refresh_token"] as? String ?? previous?.refresh,
            expires: (object["expires_in"] as? Double).map { now.addingTimeInterval($0) },
            clientID: clientID,
            server: server
        )
    }

    /// A POST to an OAuth endpoint, which explains a refusal in `error` / `error_description`.
    static func post(_ url: URL, body: Data, type: String) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        let (data, response) = try await HTTP.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let error = object["error"] as? String {
                throw AccountError.denied(object["error_description"] as? String ?? error)
            }
            throw AccountError.classify("HTTP \(status) \(sample(data))")
        }
        return data
    }

    /// The start of a payload, for an error message that shows what came back.
    static func sample(_ data: Data) -> String {
        sample(String(decoding: data, as: UTF8.self))
    }

    static func sample(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > 300 ? String(flat.prefix(300)) + "…" : flat
    }
}

/// A one-shot HTTP server on 127.0.0.1 that waits for the browser to come
/// back from the consent page with `GET /callback?…`, answers with a short
/// page, and stops. Needs `com.apple.security.network.server` in the sandbox.
final class LoopbackCallback: @unchecked Sendable {
    // All mutable state is touched on `queue` only.
    private let queue = DispatchQueue(label: "dev.koban.oauth-callback")
    private let listener: NWListener
    private var ready: CheckedContinuation<UInt16, Error>?
    private var waiting: CheckedContinuation<String, Error>?
    private var outcome: Result<String, Error>?

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    /// Binds a free port and returns it.
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                ready = continuation
                listener.stateUpdateHandler = { [self] state in
                    switch state {
                    case .ready:
                        ready?.resume(returning: listener.port?.rawValue ?? 0)
                        ready = nil
                    case .failed(let error):
                        ready?.resume(throwing: error)
                        ready = nil
                        finish(.failure(error))
                    case .cancelled:
                        // Stopped before it was ready, by a second sign-in.
                        ready?.resume(throwing: AccountError.cancelled)
                        ready = nil
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [self] connection in accept(connection) }
                listener.start(queue: queue)
            }
        }
    }

    /// The request target of the callback, such as `/callback?code=…&state=…`.
    func callback(timeout: TimeInterval) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                if let outcome { return continuation.resume(with: outcome) }
                waiting = continuation
                queue.asyncAfter(deadline: .now() + timeout) { [self] in finish(.failure(AccountError.timedOut)) }
            }
        }
    }

    func stop() {
        queue.async { [self] in finish(.failure(AccountError.cancelled)) }
    }

    private func finish(_ result: Result<String, Error>) {
        guard outcome == nil else { return }
        outcome = result
        listener.cancel()
        waiting?.resume(with: result)
        waiting = nil
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [self] data, _, complete, error in
            let buffer = buffer + (data ?? Data())
            guard buffer.range(of: Data("\r\n\r\n".utf8)) != nil || complete || error != nil || buffer.count > 65_536 else {
                return read(connection, buffer)
            }
            // "GET /callback?code=…&state=… HTTP/1.1"
            let line = String(decoding: buffer.prefix { $0 != 13 && $0 != 10 }, as: UTF8.self).split(separator: " ")
            let target = line.count >= 2 && line[0] == "GET" ? String(line[1]) : ""
            guard target.hasPrefix("/callback") else {
                // Favicons and anything else a browser tries: not ours.
                return respond(connection, status: "404 Not Found", body: "")
            }
            respond(connection, status: "200 OK", body: Self.page)
            finish(.success(target))
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String) {
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private static let page = """
    <!doctype html><html><head><meta charset="utf-8"><title>Koban</title>
    <style>body{font:16px -apple-system,"PingFang SC",sans-serif;margin:20vh auto;max-width:28em;text-align:center;color:#333}</style>
    </head><body><p>可以回到 Koban 了，这个页面可以关掉。</p><p>You can return to Koban and close this page.</p></body></html>
    """
}

/// Codable values as generic passwords in the login keychain, one per service.
struct KeychainItem<Value: Codable> {
    let service: String
    var account = "default"

    private var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
    ] }

    func read() -> Value? {
        var result: AnyObject?
        var search = query
        search[kSecReturnData as String] = true
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    func write(_ value: Value) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// The TradingView tokens.
let TokenStore = KeychainItem<OAuth.Tokens>(service: "dev.koban.Koban.tradingview", account: "oauth")
