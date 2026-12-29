import Foundation

enum SearchTitle {
    static func stripIndex(_ input: String) -> String {
        // Normalize only the prefix for recognition; preserve the actual title.
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first == "(" || first == "（",
              let end = trimmed.firstIndex(where: { $0 == ")" || $0 == "）" }) else { return trimmed }
        let prefix = String(trimmed[trimmed.index(after: trimmed.startIndex)..<end])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{309B}", with: "\u{3099}")
            .replacingOccurrences(of: "\u{309C}", with: "\u{309A}")
            .folding(options: .widthInsensitive, locale: Locale(identifier: "ja_JP"))
            .precomposedStringWithCompatibilityMapping
        guard prefix.count == 1, let scalar = prefix.unicodeScalars.first,
              prefix.unicodeScalars.count == 1,
              (0x3041...0x3096).contains(scalar.value) || (0x30A1...0x30FA).contains(scalar.value) ||
              (0x4E00...0x9FFF).contains(scalar.value) || (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
        else { return trimmed }
        let rest = String(trimmed[trimmed.index(after: end)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? trimmed : rest
    }
}
