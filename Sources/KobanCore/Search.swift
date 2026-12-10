import Foundation

/// TradingView's public symbol search. It answers 403 without the two
/// tradingview.com headers.
enum Search {
    static func request(_ text: String, language: String) -> URLRequest {
        var components = URLComponents(string: "https://symbol-search.tradingview.com/symbol_search/v3/")!
        components.queryItems = [
            URLQueryItem(name: "text", value: text),
            URLQueryItem(name: "hl", value: "0"),
            URLQueryItem(name: "lang", value: language),
            URLQueryItem(name: "domain", value: "production"),
        ]
        // URLComponents leaves `+` alone, which servers read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!, timeoutInterval: 10)
        request.setValue("https://www.tradingview.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.tradingview.com/", forHTTPHeaderField: "Referer")
        return request
    }

    private struct Response: Decodable {
        struct Contract: Decodable {
            let symbol: String?
        }
        struct Item: Decodable {
            let symbol: String?
            let prefix: String?
            let source_id: String?
            let exchange: String?
            let description: String?
            let type: String?
            let typespecs: [String]?
            let currency_code: String?
            let logoid: String?
            let baseCurrencyLogoid: String?
            let currencyLogoid: String?
            let contracts: [Contract]?

            enum CodingKeys: String, CodingKey {
                case symbol, prefix, source_id, exchange, description, type, typespecs, currency_code, logoid, contracts
                case baseCurrencyLogoid = "base-currency-logoid"
                case currencyLogoid = "currency-logoid"
            }
        }
        let symbols: [Item]
    }

    private static let decoder = JSONDecoder()

    /// TradingView types folded away under the main hits: a name like 小米 or 腾讯 matches dozens.
    static let foldedTypes: Set<String> = ["warrant", "structured", "bond"]

    /// Search results as assets, best match first, one per symbol id.
    static func results(from data: Data) throws -> SearchResults {
        guard let decoded = try? decoder.decode(Response.self, from: data) else {
            throw MarketError.server("unexpected search response")
        }
        var seen = Set<String>(minimumCapacity: decoded.symbols.count)
        var results = SearchResults()
        for result in decoded.symbols {
            guard var ticker = result.symbol,
                  let source = result.prefix ?? result.source_id ?? result.exchange
            else { continue }
            // A futures root such as COMEX:GC does not quote; its continuous contract GC1! does.
            if let contract = result.contracts?.first?.symbol {
                ticker = contract
            }
            let id = "\(source):\(ticker)"
            guard seen.insert(id).inserted else { continue }
            let asset = Asset(
                id: id,
                ticker: ticker,
                name: result.description ?? ticker,
                kind: Wire.kind(type: result.type, typespecs: result.typespecs ?? []),
                exchange: result.exchange ?? source,
                currency: result.currency_code ?? "",
                logos: Wire.logos(
                    logo: result.logoid,
                    base: result.baseCurrencyLogoid,
                    quote: result.currencyLogoid
                )
            )
            if foldedTypes.contains(result.type ?? "") { results.derivatives.append(asset) } else { results.assets.append(asset) }
        }
        return results
    }

    /// Several sources' results as one: the first source's order, then what the others add; one row
    /// per id. A later source fills in a missing logo and, with `chineseNames`, a Chinese name.
    static func merge(_ lists: [SearchResults], chineseNames: Bool) -> SearchResults {
        var rows: [(asset: Asset, folded: Bool)] = [], index: [String: Int] = [:]
        for list in lists {
            for (asset, folded) in list.assets.map({ ($0, false) }) + list.derivatives.map({ ($0, true) }) {
                guard let at = index[asset.id] else {
                    index[asset.id] = rows.count
                    rows.append((asset, folded))
                    continue
                }
                if chineseNames, asset.name.containsChinese, !rows[at].asset.name.containsChinese { rows[at].asset.name = asset.name }
                if rows[at].asset.logos.isEmpty { rows[at].asset.logos = asset.logos }
            }
        }
        return SearchResults(assets: rows.filter { !$0.folded }.map(\.asset), derivatives: rows.filter(\.folded).map(\.asset))
    }
}

/// One search: the main hits, and warrants, CBBCs, structured products and bonds folded under them.
public struct SearchResults: Equatable, Sendable {
    public var assets: [Asset] = []
    public var derivatives: [Asset] = []

    public init(assets: [Asset] = [], derivatives: [Asset] = []) {
        self.assets = assets
        self.derivatives = derivatives
    }

    public var isEmpty: Bool { assets.isEmpty && derivatives.isEmpty }
}

extension String {
    var containsChinese: Bool { unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }
}

/// Why a market request failed. The interface decides how to word it.
public enum MarketError: Error, Equatable, Sendable {
    /// No connection to TradingView right now.
    case offline
    /// TradingView did not answer in time.
    case timeout
    /// TradingView does not know the symbol.
    case unknownSymbol(String)
    /// Anything else TradingView reported, verbatim.
    case server(String)
}
