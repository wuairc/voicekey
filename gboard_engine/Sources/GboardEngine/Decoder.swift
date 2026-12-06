import Foundation

public enum PinyinMode: String, Sendable, CaseIterable {
    /// 全拼
    case quanpin
    /// 小鹤双拼
    case flypy
}

/// 解码参数。数值全部是对数域代价（越小越好）。
///
/// 来源分三类，在 README 里有逐项说明：
/// - GBoard 逆向 [观察] 值：`spatial` 的高斯系数、`dominanceThreshold = ln2`；
/// - GBoard 的 [推断] 语义、需要用新词库重新标定的值：`substitutionCost`；
/// - 本引擎因缺少 GBoard 的 bigram 模型而引入的补充项：`wordPenalty`、`abbreviationCost`、
///   `completionCost`、`prefixLeftoverPenalty`。
public struct EngineConfig: Equatable, Sendable {
    public var mode: PinyinMode = .flypy
    public var spatial = SpatialConfig()

    /// 空间证据权重：邻键代价 = (高斯对数似然损失) × spatialWeight。
    public var spatialWeight: Float = 0.5
    /// 每用一次「非字面键」的固定代价。GBoard `PinyinCorrectionModel` 的默认替换代价是 9.0（[观察]），
    /// 那是在它自己的词典与 bigram 上标定的；换 rime-ice 后需重新标定，见 README 的基准结果。
    public var substitutionCost: Float = 0.5
    /// 纠错候选要排在字面候选前面，必须至少领先这么多（GBoard 拉丁侧默认 ln2，[观察]）。
    public var dominanceThreshold: Float = 0.6931472
    /// 音节格剪枝：只保留代价在最优路径 `syllableBeam` 以内的音节边。
    public var syllableBeam: Float = 16
    /// 简拼（单个字母代表声母）相对完整音节的额外代价。
    public var abbreviationCost: Float = 4.0
    /// 只有落点足够接近的邻键才允许当简拼用（对数似然损失上限）。
    public var abbreviationMaxPenalty: Float = 2.5
    /// 候选词比输入多出音节（补全）的额外代价，按多出的音节数计。
    public var completionCost: Float = 3.0
    /// 候选词只覆盖输入前缀时，每个剩余按键的额外代价。取值要保证：完整覆盖输入的常用词排在只覆盖前缀的词前面，
    /// 同时常用单字（飞、非……）要排在纠错词和补全词之前，逐字选词时不必翻页去找。
    public var prefixLeftoverPenalty: Float = 3.0
    /// 组句时每个词的额外代价，即一元语言模型的归一化项 ln(Σw)。
    /// 默认 `nil` 表示取词典实测的 `ln(Σw)`；显式设值可覆盖（基准工具用它做扫描）。
    public var wordPenalty: Float? = nil
    /// 输入无法成词时，逐字母照搬的代价。
    public var rawWordCost: Float = 40
    /// 候选总数上限（含原样照搬的字母串）。键盘的候选条只露出一部分，展开后的网格可以翻页，所以给足：
    /// 要装得下一个音节的全部同音字（yi 有 124 个）加上纠错词和补全词。
    public var maxCandidates: Int = 600
    /// 同一音节序列保留多少个同音词，按权重从高到低取。
    /// 一个音节的同音字全部保留（yi 有 124 个）：取少了「猪」这类排在权重第 7 位以后的字就选不到，
    /// 空出的位置还会被纠错候选占掉。
    public var maxHomophonesPerEdge: Int = 500
    /// 候选里最多留几个「只覆盖输入前缀」的词。前缀候选里有大量简拼得来的字（输入 yi 时，y 可以当所有 y 开头读音的简拼），
    /// 不限量会把当前读音的生僻同音字挤出候选列表。
    public var maxPrefixCandidates: Int = 80
    /// 每个补全节点取几个候选。
    public var maxCompletionsPerNode: Int = 3

    // MARK: 英文（中文状态下混输英文；键盘的英文状态只用这一部分）

    /// 加载了英文词典时，候选里带英文词
    public var englishEnabled = true
    /// 每个英文候选的固定代价。英文词频表来自字幕语料，常用短词的比例比在中文对话里高得多，
    /// 所以再加一道代价。标定结果：`hello`、`good`、`china` 排第一，`ok` 第二；
    /// 同时也是拼音的短词（`he`、`ma`、`ni`，全拼的 `man`、`she`）仍然中文在前。
    public var englishCost: Float = 2.0
    /// 英文补全词（以打的字母开头的更长单词）的额外代价
    public var englishCompletionCost: Float = 4.0
    /// 打了至少几个字母才给英文补全词
    public var englishMinCompletion = 3
    /// 打了至少几个字母才给英文纠错词
    public var englishMinCorrection = 3
    /// 英文纠错：漏打、多打一个字母或相邻两键打反的代价
    public var englishEditCost: Float = 1.5
    /// 漏打的键不在邻键范围里（手指完全没碰到那个键）时再加的代价
    public var englishMissCost: Float = 2.0

    public init() {}
}

/// 一个候选。
public struct Candidate: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// 整句（由多个词组成）
        case sentence
        /// 恰好覆盖全部输入的词
        case word
        /// 只覆盖输入前缀的词
        case prefix
        /// 补全（词比输入长）
        case completion
        /// 原样照搬输入的字母
        case raw
    }

    public let text: String
    public let pinyin: String
    /// 总代价（未含纠错优势门槛）。
    public let cost: Float
    /// 路径上用了几个非字面键。0 表示完全按字面输入得到，是「字面候选」。
    public let substitutions: Int
    public let kind: Kind
    /// 这个候选用掉了输入里的几个按键。只覆盖输入前缀的词（`kind == .prefix`）小于输入长度，其余都等于输入长度。
    public let covered: Int

    public var isLiteral: Bool { substitutions == 0 }
}

/// 解码器：带权按键序列 → 音节格 → 词格 → 排序后的候选。
///
/// 对应 GBoard `i18n/input/engine/hmm` 的三段式结构：
/// `BFSTokenDecoder`（音节切分）→ `BulkInputLatticeBuilder` + `MarisaTrie` 系统词典（词格）→
/// `ViterbiDecoder` + 候选排序与字面保护。
final class Decoder {
    private struct SylEdge {
        let from: Int
        let to: Int
        let token: Int
        var cost: Float
        var subs: Int
    }

    private struct WordEdge {
        let from: Int
        let to: Int
        let cost: Float
        let subs: Int
        let entries: Range<Int>
    }

    private struct CompletionNode {
        let range: Range<Int>
        let cost: Float
        let subs: Int
        let path: [Int]
    }

    /// 草稿：一个还没生成文字的候选。
    ///
    /// 一次解码的草稿有几千个，最后只留前几百个；所以词典词条只记编号，排完序再给入选的生成文字。
    private struct Draft {
        enum Text {
            /// 词典词条的编号
            case entry(Int)
            /// 组句、照搬这类不在词典里的文字
            case literal(text: String, pinyin: String)
        }
        var text: Text
        var cost: Float
        var subs: Int
        var kind: Candidate.Kind
        /// 覆盖到输入的第几个按键
        var covered: Int

        func word(_ dict: PinyinDictionary) -> String {
            switch text {
            case .entry(let e): return dict.word(e)
            case .literal(let s, _): return s
            }
        }
        func pinyin(_ dict: PinyinDictionary) -> String {
            switch text {
            case .entry(let e): return dict.pinyin(e)
            case .literal(_, let p): return p
            }
        }
    }

    private final class TrieNode {
        var children: [Character: TrieNode] = [:]
        var token = -1
    }

    private let dict: PinyinDictionary
    private let config: EngineConfig
    private let root: TrieNode
    private let tableSyllables: [String]
    private let byInitial: [Character: [Int]]
    private let flypyByCode: [String: [Int]]
    private let flypyByInitial: [Character: [Int]]
    private let maxWordDepth = 12
    private static let searchBudget = 400_000
    private var english: EnglishDecoder?

    init(dictionary: PinyinDictionary, table: PinyinTable, config: EngineConfig, englishDictionary: EnglishDictionary? = nil) {
        self.dict = dictionary
        self.config = config
        english = englishDictionary.map { EnglishDecoder(dictionary: $0, chineseTotal: dictionary.logTotalWeight) }

        let rootNode = TrieNode()
        var byInitial: [Character: [Int]] = [:]
        for (id, syl) in table.syllables.enumerated() {
            var node = rootNode
            for ch in syl {
                node = node.children[ch] ?? {
                    let n = TrieNode()
                    node.children[ch] = n
                    return n
                }()
            }
            node.token = id
            if let first = syl.first { byInitial[first, default: []].append(id) }
        }

        var byCode: [String: [Int]] = [:]
        var flyInitial: [Character: [Int]] = [:]
        for (id, codes) in table.flypyCodes.enumerated() {
            for code in codes {
                byCode[code, default: []].append(id)
                if let first = code.first { flyInitial[first, default: []].append(id) }
            }
        }
        self.root = rootNode
        self.tableSyllables = table.syllables
        self.byInitial = byInitial
        flypyByCode = byCode
        flypyByInitial = flyInitial
    }

    // MARK: - 音节格

    /// 每次点击的候选键 → 音节格。返回按起点分组的音节边。
    private func buildLattice(_ alts: [[KeyAlternative]], hits: [Character]) -> [[SylEdge]] {
        let n = alts.count
        var edges: [SylEdge] = []
        let w = config.spatialWeight

        /// 用一个非字面键的代价：固定替换代价 + 它相对最佳键的高斯似然损失。
        func keyCost(_ a: KeyAlternative) -> Float { a.penalty * w }
        func subs(_ a: KeyAlternative, _ i: Int) -> Int { a.key == hits[i] ? 0 : 1 }
        func subst(_ a: KeyAlternative, _ i: Int) -> Float { a.key == hits[i] ? 0 : config.substitutionCost }
        func add(_ from: Int, _ to: Int, _ token: Int, _ cost: Float, _ s: Int) {
            edges.append(SylEdge(from: from, to: to, token: token, cost: cost, subs: s))
        }

        switch config.mode {
        case .quanpin:
            for i in 0..<n {
                // 简拼：一个字母 = 声母
                for a in alts[i] where a.penalty <= config.abbreviationMaxPenalty {
                    let c = keyCost(a) + subst(a, i) + config.abbreviationCost
                    for syl in byInitial[a.key] ?? [] {
                        add(i, i + 1, syl, c, subs(a, i))
                    }
                }
                // 完整音节：在音节 trie 上沿候选字母做 DFS
                var stack: [(node: TrieNode, pos: Int, cost: Float, subs: Int)] = [(root, i, 0, 0)]
                while let (node, pos, cost, s) = stack.popLast() {
                    guard pos < n else { continue }
                    for a in alts[pos] {
                        guard let child = node.children[a.key] else { continue }
                        let c = cost + keyCost(a) + subst(a, pos)
                        let ss = s + subs(a, pos)
                        if child.token >= 0 { add(i, pos + 1, child.token, c, ss) }
                        if pos + 1 < n { stack.append((child, pos + 1, c, ss)) }
                    }
                }
            }
        case .flypy:
            for i in 0..<n {
                for a in alts[i] where a.penalty <= config.abbreviationMaxPenalty {
                    let c = keyCost(a) + subst(a, i) + config.abbreviationCost
                    for syl in flypyByInitial[a.key] ?? [] {
                        add(i, i + 1, syl, c, subs(a, i))
                    }
                }
                guard i + 1 < n else { continue }
                for a in alts[i] {
                    for b in alts[i + 1] {
                        guard let syls = flypyByCode["\(a.key)\(b.key)"] else { continue }
                        let c = keyCost(a) + keyCost(b) + subst(a, i) + subst(b, i + 1)
                        let ss = subs(a, i) + subs(b, i + 1)
                        for syl in syls { add(i, i + 2, syl, c, ss) }
                    }
                }
            }
        }

        // 去重：同一 (起点, 终点, 音节) 只留代价最小的一条
        var dedup: [Int: Int] = [:]
        var kept: [SylEdge] = []
        let stride = dict.syllables.count + 1
        for e in edges {
            let key = (e.from * stride + e.token) * (n + 1) + e.to
            if let idx = dedup[key] {
                if e.cost < kept[idx].cost || (e.cost == kept[idx].cost && e.subs < kept[idx].subs) {
                    kept[idx] = e
                }
            } else {
                dedup[key] = kept.count
                kept.append(e)
            }
        }

        // 剪枝：到达每个位置的最小代价；只保留不比最优路径超出 beam 的边
        var reach = [Float](repeating: .infinity, count: n + 1)
        reach[0] = 0
        var byFrom = [[SylEdge]](repeating: [], count: n)
        for e in kept { byFrom[e.from].append(e) }
        for i in 0..<n where reach[i] < .infinity {
            for e in byFrom[i] { reach[e.to] = min(reach[e.to], reach[i] + e.cost) }
        }
        var result = [[SylEdge]](repeating: [], count: n)
        for i in 0..<n where reach[i] < .infinity {
            result[i] = byFrom[i].filter { reach[i] + $0.cost <= reach[$0.to] + config.syllableBeam }
        }
        return result
    }

    // MARK: - 词格

    /// 沿音节格在词典里做 DFS，收集所有「词边」与输入末尾的补全节点。
    private func searchWords(_ lattice: [[SylEdge]]) -> (words: [WordEdge], completions: [CompletionNode]) {
        let n = lattice.count
        var words: [WordEdge] = []
        var completions: [CompletionNode] = []
        var budget = Self.searchBudget

        func dfs(_ pos: Int, _ range: Range<Int>, _ depth: Int, _ cost: Float, _ subs: Int, _ path: [Int]) {
            guard budget > 0 else { return }
            for e in lattice[pos] {
                budget -= 1
                let child = dict.childRange(range, depth: depth, token: e.token)
                guard !child.isEmpty else { continue }
                let exact = dict.exactRange(child, depth: depth + 1)
                let rest = exact.upperBound..<child.upperBound
                let c = cost + e.cost
                let s = subs + e.subs
                if !exact.isEmpty {
                    words.append(WordEdge(from: startPos, to: e.to, cost: c, subs: s,
                                          entries: exact.prefix(config.maxHomophonesPerEdge)))
                }
                if e.to == n {
                    // 补全只针对从输入起点开始的路径，否则会丢掉开头几个字母
                    if !rest.isEmpty, startPos == 0 {
                        completions.append(CompletionNode(range: rest, cost: c, subs: s, path: path + [e.token]))
                    }
                } else if depth + 1 < maxWordDepth {
                    dfs(e.to, rest, depth + 1, c, s, path + [e.token])
                }
            }
        }

        for start in 0..<n {
            startPos = start
            dfs(start, dict.rootRange, 0, 0, 0, [])
        }
        return (words, completions)
    }

    private var startPos = 0

    // MARK: - 调试

    /// 打印音节格，供调试与测试使用。
    func debugLattice(_ alts: [[KeyAlternative]], hits: [Character]) -> String {
        let lattice = buildLattice(alts, hits: hits)
        var lines: [String] = ["alts=" + alts.map { $0.map { String(format: "%@:%.2f", String($0.key), $0.penalty) }.joined(separator: " ") }.joined(separator: " | ")]
        for (i, edges) in lattice.enumerated() {
            lines.append("from \(i): " + edges.map {
                "\(tableSyllables[$0.token])#\($0.token)[\($0.to)] cost=\(String(format: "%.2f", $0.cost)) subs=\($0.subs)"
            }.joined(separator: "  "))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 入口

    func decode(alternatives alts: [[KeyAlternative]], hits: [Character]) -> [Candidate] {
        let n = alts.count
        guard n > 0 else { return [] }
        let lattice = buildLattice(alts, hits: hits)
        let (wordEdges, completions) = searchWords(lattice)

        var drafts: [Draft] = []

        func wordDrafts(_ edge: WordEdge, kind: Candidate.Kind, extra: Float) {
            for entry in edge.entries {
                let c = edge.cost - dict.logWeight(entry) + extra
                drafts.append(Draft(text: .entry(entry), cost: c, subs: edge.subs, kind: kind, covered: edge.to))
            }
        }

        // 1. 恰好覆盖全部输入的词；2. 只覆盖前缀的词
        for edge in wordEdges where edge.from == 0 {
            if edge.to == n {
                wordDrafts(edge, kind: .word, extra: 0)
            } else {
                wordDrafts(edge, kind: .prefix, extra: config.prefixLeftoverPenalty * Float(n - edge.to))
            }
        }

        // 3. 补全：输入末尾所在词典节点的后代里取权重最高的几个
        var seenCompletion = Set<Int>()
        for node in completions {
            for (entry, _) in dict.topEntries(in: node.range, limit: config.maxCompletionsPerNode) {
                guard seenCompletion.insert(entry).inserted else { continue }
                let extraTokens = Float(dict.tokenLength(entry) - node.path.count)
                let c = node.cost - dict.logWeight(entry) + config.completionCost * extraTokens
                drafts.append(Draft(text: .entry(entry), cost: c, subs: node.subs, kind: .completion, covered: n))
            }
        }

        // 4. 组句：在位置节点上做 Viterbi，词边 + 逐字母照搬的兜底边
        let wordPenalty = config.wordPenalty ?? dict.logTotalWeight
        var best = [Float](repeating: .infinity, count: n + 1)
        var back = [(from: Int, text: String, pinyin: String, subs: Int)?](repeating: nil, count: n + 1)
        best[0] = 0
        for j in 1...n {
            if best[j - 1] < .infinity, j - 1 < hits.count {
                best[j] = best[j - 1] + config.rawWordCost
                back[j] = (j - 1, String(hits[j - 1]), String(hits[j - 1]), 0)
            }
            for edge in wordEdges where edge.to == j {
                guard edge.from < j, best[edge.from] < .infinity else { continue }
                guard let entry = edge.entries.first else { continue }
                let c = best[edge.from] + edge.cost - dict.logWeight(entry) + wordPenalty
                if c < best[j] {
                    best[j] = c
                    back[j] = (edge.from, dict.word(entry), dict.pinyin(entry), edge.subs)
                }
            }
        }
        if best[n] < .infinity {
            var text = "", pinyin = "", subs = 0
            var at = n
            var parts: [String] = [], pinyins: [String] = []
            while at > 0, let b = back[at] {
                parts.append(b.text); pinyins.append(b.pinyin); subs += b.subs
                at = b.from
            }
            text = parts.reversed().joined()
            pinyin = pinyins.reversed().joined(separator: " ")
            // 路径含 k 个词时只记 k−1 个词惩罚：单个词组成的「句子」与对应的单词候选同价。
            drafts.append(Draft(text: .literal(text: text, pinyin: pinyin), cost: best[n] - wordPenalty, subs: subs, kind: .sentence, covered: n))
        }

        // 5. 英文候选：和中文候选用同一个量纲的代价，一起排序
        if config.englishEnabled, let english {
            for d in english.decode(alts: alts, hits: hits, config: config) {
                drafts.append(Draft(text: .literal(text: d.text, pinyin: d.text), cost: d.cost, subs: d.subs,
                                    kind: d.kind, covered: n))
            }
        }

        // 6. 排序与字面保护
        return rank(drafts, raw: String(hits))
    }

    /// 只出英文候选（键盘切到英文状态时用）：字面词、纠错词、补全词，按代价排序。
    /// 补全从 2 个字母起给。不含原样照搬的字母串。
    func decodeEnglish(alternatives alts: [[KeyAlternative]], hits: [Character]) -> [Candidate] {
        guard let english else { return [] }
        let list = english.decode(alts: alts, hits: hits, config: config, minCompletion: 2)
        return list
            .sorted {
                let l = $0.cost + ($0.subs > 0 ? config.dominanceThreshold : 0)
                let r = $1.cost + ($1.subs > 0 ? config.dominanceThreshold : 0)
                if l != r { return l < r }
                return $0.subs < $1.subs
            }
            .prefix(12)
            .map { Candidate(text: $0.text, pinyin: $0.text, cost: $0.cost, substitutions: $0.subs, kind: $0.kind,
                             covered: hits.count) }
    }

    /// 候选排序。规则（对应 GBoard 的「字面候选一等公民 + 纠错优势门槛」）：
    /// 1. 含替换的候选额外加 `dominanceThreshold`，只有明显更好才能排到字面候选前面；
    /// 2. 同一代价时字面候选优先、整句优先；
    /// 3. 原样照搬的字母串固定放在第 2 位，随时可取。
    private func rank(_ drafts: [Draft], raw: String) -> [Candidate] {
        func priority(_ k: Candidate.Kind) -> Int {
            switch k {
            case .sentence: return 0
            case .word: return 1
            case .prefix: return 2
            case .completion: return 3
            case .raw: return 4
            }
        }
        struct Scored {
            let effective: Float
            let draft: Draft
        }
        // 先按分数排出名词条（这一步不生成文字），多取一些，够扣除同文字的重复
        let sorted = drafts.map { d in
            Scored(effective: d.cost + (d.subs > 0 ? config.dominanceThreshold : 0), draft: d)
        }.sorted {
            if $0.effective != $1.effective { return $0.effective < $1.effective }
            if $0.draft.subs != $1.draft.subs { return $0.draft.subs < $1.draft.subs }
            return priority($0.draft.kind) < priority($1.draft.kind)
        }
        var seenText = Set<String>()
        var result: [Candidate] = []
        var prefixes = 0
        for s in sorted where result.count < config.maxCandidates - 1 {
            if s.draft.kind == .prefix {
                guard prefixes < config.maxPrefixCandidates else { continue }
                prefixes += 1
            }
            let text = s.draft.word(dict)
            // 同一文字只留排在前面的那个（分数相同则字面优先、整句优先）
            guard seenText.insert(text).inserted else { continue }
            result.append(Candidate(text: text, pinyin: s.draft.pinyin(dict), cost: s.draft.cost,
                                    substitutions: s.draft.subs, kind: s.draft.kind, covered: s.draft.covered))
        }
        let rawCandidate = Candidate(text: raw, pinyin: raw, cost: .infinity, substitutions: 0, kind: .raw, covered: raw.count)
        if let i = result.firstIndex(where: { $0.text == raw }) {
            result[i] = rawCandidate
        } else {
            result.insert(rawCandidate, at: min(1, result.count))
        }
        return Array(result.prefix(config.maxCandidates))
    }
}
