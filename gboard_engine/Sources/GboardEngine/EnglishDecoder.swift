import Foundation

/// 英文候选：按打的字母查英文词典，给出三种候选，和中文候选放在同一个列表里比分数。
///
/// 对应 GBoard 中文拼音引擎里的英文部分：它没有为中文里的英文另起一套解码器，而是把英文词表
/// （`pinyin_system_english_dictionary`）和单个字母的 token 表接在同一个解码网络上，
/// 英文词和中文词用同一套语言模型分数竞争，所以中英文可以在不切换输入法的情况下混着输。
/// 本引擎的简化做法：
///
/// 1. 字面词：打的字母正好是一个词（`hello`）；
/// 2. 纠错词：和打的字母只差一处（邻键替换、漏打、多打、相邻两键打反），按落点算邻键代价；
/// 3. 补全词：以打的字母开头的更长单词（`hel` → `hello`、`help`）。
///
/// 英文词频换算到中文词典的量纲后再比较：两边都按「占各自总权重的比例」计价，再加一个固定调节项
/// `englishCost`。词频表来自字幕语料，短小的常用英文词在里面的比例远高于它们在中文对话里的比例，
/// 所以调节项取正值，让中文输入时英文词只在该出现的时候出现。
struct EnglishDraft {
    let text: String
    let cost: Float
    let subs: Int
    let kind: Candidate.Kind
}

final class EnglishDecoder {
    private let dict: EnglishDictionary
    private let englishTotal: Float
    /// 中文词典的 ln(Σ权重)，用来把英文词频换算到同一个量纲
    private let chineseTotal: Float

    init(dictionary: EnglishDictionary, chineseTotal: Float) {
        self.dict = dictionary
        self.englishTotal = dictionary.logTotalWeight
        self.chineseTotal = chineseTotal
    }

    func decode(alts: [[KeyAlternative]], hits: [Character], config: EngineConfig,
                minCompletion: Int? = nil, completions: Int = 5) -> [EnglishDraft] {
        let typed: [UInt8] = hits.compactMap { $0.isASCII && $0.isLowercase ? $0.asciiValue! : nil }
        let n = typed.count
        guard n > 0, n == hits.count, n == alts.count else { return [] }
        // 英文词的代价：调节项 + 量纲换算 − ln(词频)
        let base = config.englishCost + chineseTotal - englishTotal
        func cost(_ entry: Int) -> Float { base - dict.logWeight(entry) }

        /// 每个词只留代价最低的一种来路
        var best: [Int: (cost: Float, subs: Int, kind: Candidate.Kind)] = [:]
        func offer(_ entry: Int, _ c: Float, _ subs: Int, _ kind: Candidate.Kind) {
            if let old = best[entry], old.cost <= c { return }
            best[entry] = (c, subs, kind)
        }

        // 1. 字面词
        if let e = dict.lookup(typed) { offer(e, cost(e), 0, .word) }

        // 关了邻键纠错（每次按键只有按到的那个键）就不做英文纠错，候选全是字面的。
        // 只打了一两个字母时也不纠：差一个字母的词太多（打了 v 给出 tv、iv），而且这两个字母多半是拼音
        let literalOnly = alts.allSatisfy { $0.count <= 1 } || n < config.englishMinCorrection
        // 2. 纠错词：只差一处。替换只用落点附近的邻键，其余几种改动按固定代价
        let w = config.spatialWeight
        let edit = config.englishEditCost
        let maxPenalty = config.abbreviationMaxPenalty
        for i in 0..<n where !literalOnly {
            for a in alts[i] where a.key != hits[i] && a.penalty <= maxPenalty {
                guard let byte = a.key.asciiValue else { continue }
                // 替换：`gello` → `hello`
                var sub = typed
                sub[i] = byte
                if let e = dict.lookup(sub) { offer(e, cost(e) + a.penalty * w + config.substitutionCost, 1, .word) }
                // 漏打了一个键：`hllo` → `hello`
                var ins = typed
                ins.insert(byte, at: i)
                if let e = dict.lookup(ins) { offer(e, cost(e) + a.penalty * w + edit, 1, .word) }
            }
            // 漏打的键不在邻键里（手指完全没碰到）：第 i 位任意补一个字母
            for byte in UInt8(97)...122 where !alts[i].contains(where: { $0.key.asciiValue == byte }) {
                var ins = typed
                ins.insert(byte, at: i)
                if let e = dict.lookup(ins) { offer(e, cost(e) + edit + config.englishMissCost, 1, .word) }
            }
            // 多打了一个键：`helllo` → `hello`
            var del = typed
            del.remove(at: i)
            if let e = dict.lookup(del) { offer(e, cost(e) + edit, 1, .word) }
        }
        // 相邻两键打反：`helo` 不会，`teh` → `the`
        for i in 0..<(n - 1) where !literalOnly && typed[i] != typed[i + 1] {
            var tr = typed
            tr.swapAt(i, i + 1)
            if let e = dict.lookup(tr) { offer(e, cost(e) + edit, 1, .word) }
        }

        // 3. 补全词
        let minLen = minCompletion ?? config.englishMinCompletion
        if n >= minLen {
            let literal = dict.lookup(typed)
            for (e, _) in dict.topEntries(in: dict.prefixRange(typed), limit: completions) where e != literal {
                offer(e, cost(e) + config.englishCompletionCost, 0, .completion)
            }
        }

        return best.map { EnglishDraft(text: dict.word($0.key), cost: $0.value.cost, subs: $0.value.subs, kind: $0.value.kind) }
    }
}
