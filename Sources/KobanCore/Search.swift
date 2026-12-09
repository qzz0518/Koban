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

    /// Search results as assets, best match first, one per symbol id.
    static func assets(from data: Data) throws -> [Asset] {
        guard let decoded = try? decoder.decode(Response.self, from: data) else {
            throw MarketError.server("unexpected search response")
        }
        var seen = Set<String>(minimumCapacity: decoded.symbols.count)
        var assets: [Asset] = []
        assets.reserveCapacity(decoded.symbols.count)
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
            assets.append(Asset(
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
            ))
        }
        return assets
    }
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
