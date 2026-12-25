import Foundation

enum BrowserSearch {
    static func matches(_ query: String, in text: String) -> Bool {
        let tokens = query.split(whereSeparator: { $0.isWhitespace })
        return tokens.allSatisfy { token in
            text.range(of: String(token), options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: .current) != nil
        }
    }
}
