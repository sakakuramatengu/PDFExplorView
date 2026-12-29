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
    static let additionalCues: [String: [[String]]] = ["特殊能力": [["心を読むこと","心を読む","超能力者","read minds","reads minds","telepath","telekinesis"]],"家族": [["主人公たちである一家","家族を装","家族を演じ","偽装家族","fake family","pretend to be a family","family of protagonists"]],"複数主人公": [["主人公たち","複数の中心人物","multiple protagonists","main protagonists"]],"学生": [["主人公","中心人物","protagonist","main character"],["高校生","中学生","大学生","high school student","college student"]],"学園": [["学校生活","学園生活","高校生活","first day of school","school life","high school"]],"努力": [["努力を重ね","練習を重ね","勉強に励","青春のすべてを","献身","目標に向けて努力","dedicates his youth","dedicates her youth","trains hard","studies tirelessly"]],"成長": [["成長物語","成長していく","自分自身と向き合","視野が広が","視野を広げ","coming of age","expand their horizons","personal growth"]],"友情": [["友情を育","仲間との絆","友人と支え合","form friendships","bonds of friendship"]],"異世界": [["異世界に","別世界に","another world","different world"]],"転移": [["異世界","another world"],["転移","迷い込","transported","summoned into"]],"SF": [["サイエンスフィクション","science fiction","spaceship"]],"宇宙": [["宇宙空間","宇宙船","outer space","spaceship"]],"医療": [["患者","patient"],["治療","手術","treats","surgery"]],"推理": [["事件","謎","murder","mystery"],["真相を解","犯人を突き止め","solves","investigates"]],"バトル": [["敵と戦","魔物を討伐","fights monsters","battles enemies"]],"契約結婚": [["偽装結婚","契約結婚","marriage of convenience","fake marriage"]],"正体隠し": [["正体を隠","素性を隠","身分を偽","secret identity","conceals his identity","conceals her identity"]],"ものづくり": [["道具を作","建物を作","物を作り出","ものづくり","crafts tools","builds houses"]]]
    static let extendedCues: [String: [[String]]] = ["家族": [["即席家族","家族として生活","家族を偽","家族のふり","makeshift family"]],"努力": [["目標達成のため","代表を目指して挑","目標に向かって挑","pursues his goal","earnestly face themselves"]],"成長": [["視野が少しずつ広が","視野の広がり","break new ground"]],"学園": [["高校入学","学校生活","first day of school"]],"友情": [["友情を深め","友人との絆","仲間と支え合","friendship"]],"復讐": [["復讐を誓","仇を討","seeks revenge"]],"料理": [["料理を作","料理人","prepares meals"]],"経営": [["店を経営","会社を経営","runs a shop"]],"音楽": [["音楽活動","演奏家","plays in a band"]],"サバイバル": [["生き延びるため","生存をかけ","struggles to survive"]]]
    static func semanticMatch(_ tag: String, text: String) -> Bool {
        let alternatives = [cues[tag], additionalCues[tag], extendedCues[tag]].compactMap { $0 }
        guard !alternatives.isEmpty else { return false }
        let normalized = TagLexicon.normalize(text)
        let negations = TagLexicon.negatives + ["はない", "がない", "はできない", "ができない", "ことはない", "ことがない", "ことはできない", "ことができない", "ことはできず", "ことはなかった", "わけではない"]
        return alternatives.contains { groups in groups.allSatisfy { group in
            group.contains { word in
                let needle = TagLexicon.normalize(word)
                var start = normalized.startIndex
                while start < normalized.endIndex, let range = normalized.range(of: needle, range: start..<normalized.endIndex) {
                    let tail = normalized[range.upperBound...]
                    let before = normalized[..<range.lowerBound].suffix(24)
                    if ["not ", "never ", "cannot ", "no "].contains(where: { before.hasSuffix($0) }) { start = range.upperBound; continue }
                    if !negations.contains(where: { tail.hasPrefix($0) }) { return true }
                    start = range.upperBound
                }
                return false
            }
        } }
    }
    static func candidates(_ text: String, eligible: [String], master: [String: String]) -> Set<String> {
        let dictionary = TagLexicon.candidates(text, eligible: eligible, master: master)
        return Set(dictionary.keys).union(eligible.filter { semanticMatch($0, text: text) })
    }
}
