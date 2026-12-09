import Foundation

/// TradingView's watchlist export: a `.txt` of symbols separated by commas
/// and/or newlines, where entries starting with `###` are section headers.
public enum WatchlistImport {
    /// The symbols in `text`, first occurrence order, without duplicates or section headers.
    public static func symbols(in text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        let utf8 = text.utf8
        var i = utf8.startIndex
        let end = utf8.endIndex
        while i < end {
            // Skip delimiters and leading ASCII whitespace.
            while i < end {
                let b = utf8[i]
                if b == 0x2C || b == 0x0A || b == 0x0D || b == 0x20 || b == 0x09 { // , \n \r space \t
                    utf8.formIndex(after: &i)
                } else {
                    break
                }
            }
            let tokenStart = i
            while i < end {
                let b = utf8[i]
                if b == 0x2C || b == 0x0A || b == 0x0D { break }
                utf8.formIndex(after: &i)
            }
            var tokenEnd = i
            while tokenEnd > tokenStart {
                let prev = utf8.index(before: tokenEnd)
                let b = utf8[prev]
                if b == 0x20 || b == 0x09 {
                    tokenEnd = prev
                } else {
                    break
                }
            }
            guard tokenStart < tokenEnd else { continue }
            // Skip section headers starting with "###"
            let s0 = utf8[tokenStart]
            if s0 == 0x23 {
                let p1 = utf8.index(after: tokenStart)
                if p1 < tokenEnd, utf8[p1] == 0x23 {
                    let p2 = utf8.index(after: p1)
                    if p2 < tokenEnd, utf8[p2] == 0x23 {
                        continue
                    }
                }
            }
            let token = String(text[tokenStart..<tokenEnd])
            if seen.insert(token).inserted {
                result.append(token)
            }
        }
        return result
    }
}
