import Foundation

// Built-in IDs use the append-only default order; custom IDs are request-local.
enum TagAnswerResolver {
    static func codes(_ eligible: [String]) -> [Int: String] {
        var result: [Int: String] = [:]
        for (i, tag) in TagDefaults.order.enumerated() where eligible.contains(tag) { result[i + 1] = tag }
        let custom = Set(eligible).subtracting(TagDefaults.order).sorted()
        for (i, tag) in custom.enumerated() { result[1001 + i] = tag }
        return result
    }
    static func key(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "ja_JP"))
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map { String($0) }.joined()
    }
    static let aliases: [String: String] = [
        "男性の主人公":"男性主人公", "女性の主人公":"女性主人公", "male protagonist":"男性主人公",
        "female protagonist":"女性主人公", "science fiction":"SF", "サイエンスフィクション":"SF",
        "超能力":"特殊能力", "異能":"特殊能力", "supernatural ability":"特殊能力",
        "ダークファンタジー":"ダーク", "dark fantasy":"ダーク", "slice of life":"日常",
        "異世界ファンタジー":"異世界", "isekai":"異世界", "fantasy":"ファンタジー",
        "adventure":"冒険", "action":"バトル", "romance":"恋愛", "mystery":"ミステリー",
        "学生主人公":"学生", "高校生":"学生", "少年主人公":"男性主人公",
        "少女主人公":"女性主人公", "癒し":"癒やし", "物作り":"ものづくり"
    ]
    static func resolve(_ raw: String, codes: [Int: String]) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains("$defs"), !value.hasPrefix("#/") else { return nil }
        let k = key(value)
        let number = k.hasPrefix("t") ? String(k.dropFirst()) : k
        if let id = Int(number), let tag = codes[id] { return tag }
        let exact = codes.values.filter { key($0) == k || key($0 + "作品") == k }
        if exact.count == 1 { return exact.first }
        let alias = aliases.first { key($0.key) == k }?.value
        if let alias = alias, codes.values.contains(alias) { return alias }
        return nil
    }
    static func context(_ lines: [String], line: Int) -> String {
        guard line > 0, line <= lines.count else { return "" }
        let i = line - 1
        return lines[max(0, i - 1)...min(lines.count - 1, i + 1)].joined(separator: "。")
    }
    static func sentences(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: "。！？\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 5 }
    }
}
