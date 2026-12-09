import Foundation

/// The little of the Model Context Protocol that Koban speaks: JSON-RPC over
/// streamable HTTP, where an answer comes back either as one JSON body or as a
/// server-sent event stream. Pure, so both framings are tested offline.
///
/// TradingView does not publish the result shapes of its watchlist tools, so
/// the parsers below accept the plausible spellings and, failing that, report
/// the start of what actually came back.
enum MCP {
    static func body(id: Int?, method: String, params: [String: Any]? = nil) -> Data {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let id { message["id"] = id }
        if let params { message["params"] = params }
        return (try? JSONSerialization.data(withJSONObject: message)) ?? Data()
    }

    /// The JSON-RPC message that answers `id`.
    static func message(from data: Data, contentType: String?, id: Int) throws -> [String: Any] {
        let candidates: [Any]
        if contentType?.contains("text/event-stream") == true {
            candidates = events(in: String(decoding: data, as: UTF8.self))
                .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
        } else {
            let object = try? JSONSerialization.jsonObject(with: data)
            candidates = object as? [Any] ?? object.map { [$0] } ?? []
        }
        let messages = candidates.compactMap { $0 as? [String: Any] }
        guard let message = messages.first(where: { ($0["id"] as? Int) == id || ($0["id"] as? String) == String(id) }) else {
            throw AccountError.unreadable(OAuth.sample(data))
        }
        if let error = message["error"] as? [String: Any] {
            throw AccountError.classify(error["message"] as? String ?? OAuth.sample(data))
        }
        return message
    }

    /// The `data:` payloads of a server-sent event stream, one string per event.
    static func events(in text: String) -> [String] {
        var events: [String] = [], current: [String] = []
        for line in text.components(separatedBy: .newlines) {
            if line.isEmpty {
                if !current.isEmpty { events.append(current.joined(separator: "\n")); current = [] }
            } else if line.hasPrefix("data:") {
                current.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            }
        }
        if !current.isEmpty { events.append(current.joined(separator: "\n")) }
        return events
    }

    /// What a `tools/call` returned: `structuredContent` when present,
    /// otherwise the JSON inside its text content.
    static func toolPayload(_ message: [String: Any]) throws -> Any {
        let result = message["result"] as? [String: Any] ?? [:]
        let texts = (result["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        if result["isError"] as? Bool == true {
            throw AccountError.classify(texts.joined(separator: " "))
        }
        if let structured = result["structuredContent"] { return structured }
        let parsed = texts.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
        if parsed.count == 1 { return parsed[0] }
        if !parsed.isEmpty { return parsed }
        throw AccountError.unreadable(OAuth.sample(texts.joined(separator: " ")))
    }

    static func watchlists(in payload: Any) -> [TradingViewAccount.Watchlist]? {
        if let array = payload as? [Any] {
            let lists = array.compactMap { ($0 as? [String: Any]).flatMap(watchlist(from:)) }
            return lists.isEmpty && !array.isEmpty ? nil : lists
        }
        guard let object = payload as? [String: Any] else { return nil }
        for key in ["watchlists", "watchlist", "lists", "items", "data", "result", "results"] {
            if let inner = object[key], let lists = watchlists(in: inner) { return lists }
        }
        return watchlist(from: object).map { [$0] }
    }

    static func watchlist(from object: [String: Any]) -> TradingViewAccount.Watchlist? {
        let id = ["id", "watchlist_id", "watchlistId", "list_id"].lazy.compactMap { identifier(object[$0]) }.first
        guard let id else { return nil }
        let name = ["name", "title", "watchlist_name"].lazy.compactMap { object[$0] as? String }.first ?? id
        return TradingViewAccount.Watchlist(id: id, name: name, symbols: symbols(in: object))
    }

    /// `EXCHANGE:TICKER` strings, in order, without section headers.
    static func symbols(in payload: Any) -> [String]? {
        if let array = payload as? [Any] {
            let symbols = array.compactMap(symbol(from:))
            return symbols.isEmpty && !array.isEmpty ? nil : symbols
        }
        guard let object = payload as? [String: Any] else { return nil }
        for key in ["symbols", "items", "tickers", "list", "watchlist", "data", "result"] {
            if let inner = object[key], let symbols = symbols(in: inner) { return symbols }
        }
        return nil
    }

    private static func symbol(from item: Any) -> String? {
        let text: String?
        if let string = item as? String {
            text = string
        } else if let object = item as? [String: Any] {
            text = ["symbol", "full_name", "fullName", "ticker", "id", "name"].lazy
                .compactMap { object[$0] as? String }.first { $0.contains(":") }
        } else {
            text = nil
        }
        guard let trimmed = text?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty, !trimmed.hasPrefix("###") else { return nil }
        return trimmed
    }

    private static func identifier(_ value: Any?) -> String? {
        (value as? String) ?? (value as? Int).map(String.init)
    }
}
