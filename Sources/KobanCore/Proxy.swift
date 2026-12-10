import Foundation
import Network
import Synchronization

/// A manual proxy for every Koban request, for networks that block or slow the data sources.
/// No proxy (`nil` in `Preferences.proxy`) follows the system's proxy settings.
public struct Proxy: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case http, socks5 }

    public var kind: Kind
    public var host: String
    public var port: Int

    public init(kind: Kind, host: String, port: Int) {
        self.kind = kind
        self.host = host
        self.port = port
    }

    public var isValid: Bool { configuration != nil }

    /// Nil when the host is blank or the port is out of range.
    var configuration: ProxyConfiguration? {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, let port = UInt16(exactly: port), port > 0 else { return nil }
        let endpoint = NWEndpoint.hostPort(host: .init(host), port: .init(integerLiteral: port))
        return switch kind {
        case .http: ProxyConfiguration(httpCONNECTProxy: endpoint)
        case .socks5: ProxyConfiguration(socksv5Proxy: endpoint)
        }
    }
}

/// The `URLSession` every request goes through: quotes, history, search, logos and the account.
public enum HTTP {
    private static let current = Mutex<URLSession>(.shared)

    public static var session: URLSession { current.withLock { $0 } }

    /// Routes later requests through `proxy` (nil: the system settings). Open connections keep
    /// their route; `Market.reconnect()` moves the quote socket over.
    public static func use(_ proxy: Proxy?) {
        var next = URLSession.shared
        if let configuration = proxy?.configuration {
            let config = URLSessionConfiguration.default
            config.proxyConfigurations = [configuration]
            next = URLSession(configuration: config)
        }
        let previous = current.withLock { session in
            defer { session = next }
            return session
        }
        if previous !== URLSession.shared { previous.finishTasksAndInvalidate() }
    }
}
