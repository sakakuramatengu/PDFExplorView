import Foundation

struct Fixture: Decodable {
    let name: String
    let body: String
    let required: [String]
    let forbidden: [String]
}
@main struct TagLexiconRegression {
    static func main() throws {
        let path = CommandLine.arguments.dropFirst().first ?? "Tests/TagLexiconFixtures.json"
        let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        var failed = false
        let titles: [(String, String)] = [("(ぎ)銀河鉄道999","銀河鉄道999"), ("（ご）ゴブリンスレイヤー","ゴブリンスレイヤー"), ("(き\u{3099})銀河鉄道999","銀河鉄道999"), (" (ﾊﾞ) バトル漫画","バトル漫画"), ("（ぱ）パリピ孔明","パリピ孔明"), ("(あ)作品（漫画）","作品（漫画）"), ("作品（外伝）","作品（外伝）"), ("(外伝)作品","(外伝)作品"), ("(は\u{309A})作品","作品"), ("(ぎ)","(ぎ)")]
        for (input, expected) in titles {
            if SearchTitle.stripIndex(input) != expected { print("title failure:", input); failed = true }
        }
        if TagAnswerResolver.context(["前文","根拠","後文"], line: 2) != "前文。根拠。後文" { failed = true }
        let codes = TagAnswerResolver.codes(TagDefaults.order)
        let cases: [(String, String?)] = [("T001", "異世界"), ("Ｔ００３", "SF"), ("男性の主人公", "男性主人公"), ("science fiction", "SF"), ("ダークファンタジー", "ダーク"), ("#/$defs/TagEvidence", nil), ("T999", nil)]
        for (raw, expected) in cases {
            let actual = TagAnswerResolver.resolve(raw, codes: codes)
            if actual != expected { print("resolver failure:", raw, actual ?? "nil"); failed = true }
        }
        for fixture in fixtures {
            let result = TagLexicon.candidates(fixture.body, eligible: Array(TagLexicon.hints.keys), master: [:])
            let missing = fixture.required.filter { result[$0] == nil }
            let unwanted = fixture.forbidden.filter { result[$0] != nil }
            print(fixture.name, "missing:", missing, "unwanted:", unwanted)
            if !missing.isEmpty || !unwanted.isEmpty { failed = true }
        }
        if failed { throw NSError(domain: "TagLexiconRegression", code: 1) }
    }
}
