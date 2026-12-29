import Foundation
// Semantic cues are deliberately narrow and require corroboration in original text.
enum FeatureTagBridge {
    static let cues: [String: [[String]]] = [
        "特殊能力": [["心を読む","心が読め","心の声が聞こ","テレパシー","読心術","未来を予知","時間を止め","描いた絵を実体化","具現化できる力"]],
        "家族": [["偽装家族","家族の偽装","仮初の家族","仮の家族","家族を作","家族をつく","家族として暮ら","親子の絆","家族愛"]],
        "契約結婚": [["偽装結婚","契約結婚","偽りの結婚","契約で結婚"]],
        "正体隠し": [["正体を隠","素性を隠","身分を偽","偽装身分","秘密の正体"]],
        "友情": [["仲間との絆","仲間と支え合","友人と支え合","友情を育"]],
        "努力": [["練習を重ね","努力を重ね","勉強に励","訓練を続け","鍛錬を続け"]],
        "学生": [["主人公","中心人物"],["高校生","中学生","大学生"]],
        "男性主人公": [["主人公は少年","少年が主人公","主人公は男性","男性が主人公","主人公は青年"]],
        "女性主人公": [["主人公は少女","少女が主人公","主人公は女性","女性が主人公"]],
        "複数主人公": [["複数の主人公","二人の主人公","三人の主人公","主人公たち"]],
        "頭脳戦": [["知略を競","策略を競","頭脳戦","知恵を競"]],
        "心理戦": [["心理戦","心理的な駆け引き","心理的駆け引き"]],
        "学園": [["学校生活","学園生活","高校生活"]],
        "ものづくり": [["道具を作","建物を作","物を作り出","ものづくり"]],
        "医療": [["患者"],["治療","手術"]],
        "推理": [["事件","謎"],["真相を解","犯人を突き止め"]]
    ]
    static func semanticMatch(_ tag: String, text: String) -> Bool {
        guard let groups = cues[tag] else { return false }
        let normalized = TagLexicon.normalize(text)
        let negations = TagLexicon.negatives + ["ことはない", "ことがない", "ことはできない", "ことができない", "ことはできず", "ことはなかった", "わけではない"]
        return groups.allSatisfy { group in
            group.contains { word in
                let needle = TagLexicon.normalize(word)
                var start = normalized.startIndex
                while start < normalized.endIndex, let range = normalized.range(of: needle, range: start..<normalized.endIndex) {
                    let tail = normalized[range.upperBound...]
                    if !negations.contains(where: { tail.hasPrefix($0) }) { return true }
                    start = range.upperBound
                }
                return false
            }
        }
    }
    static func candidates(_ text: String, eligible: [String], master: [String: String]) -> Set<String> {
        let dictionary = TagLexicon.candidates(text, eligible: eligible, master: master)
        return Set(dictionary.keys).union(eligible.filter { semanticMatch($0, text: text) })
    }
}
