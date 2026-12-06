import XCTest
@testable import GboardEngine

/// `TypingSession`：逐键输入、选词、退格、分词、原样上屏
final class TypingSessionTests: XCTestCase {
    private func makeSession(_ mode: PinyinMode) throws -> TypingSession? {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dict = root.appendingPathComponent("build/rime_ice_core.bin")
        guard FileManager.default.fileExists(atPath: dict.path) else { return nil }
        let table = root.appendingPathComponent("Sources/GboardEngine/Resources/pinyin_table.tsv")
        var config = EngineConfig()
        config.mode = mode
        return TypingSession(engine: try Self.makeEngine(root: root, config: config))
    }

    /// `build/` 里的词典 + 音节表（ + 英文词典，有就带上）
    private static func makeEngine(root: URL, config: EngineConfig) throws -> PinyinEngine {
        let dict = root.appendingPathComponent("build/rime_ice_core.bin")
        let table = root.appendingPathComponent("Sources/GboardEngine/Resources/pinyin_table.tsv")
        let english = root.appendingPathComponent("build/english.bin")
        return try PinyinEngine(dictionaryURL: dict, tableURL: table,
                                englishURL: FileManager.default.fileExists(atPath: english.path) ? english : nil, config: config)
    }

    private func type(_ s: String, _ session: TypingSession) {
        for c in s { session.type(TypedKey(c)) }
    }

    func testTypingThenSelectingFirstCandidateCommits() throws {
        let s = try XCTUnwrap(try makeSession(.quanpin))
        type("nihao", s)
        XCTAssertTrue(s.isComposing)
        XCTAssertEqual(s.candidates.first?.text, "你好")
        // 原样字母固定在第 2 位，随时可取
        XCTAssertEqual(s.candidates[1].kind, .raw)
        XCTAssertEqual(s.candidates[1].text, "nihao")
        XCTAssertEqual(s.select(0), "你好")
        XCTAssertFalse(s.isComposing)
        XCTAssertEqual(s.candidates, [])
        // 越界的序号不选中
        type("ni", s)
        XCTAssertNil(s.select(s.candidates.count))
        XCTAssertTrue(s.isComposing)
    }

    func testSelectingPrefixWordKeepsComposingTheRest() throws {
        let s = try XCTUnwrap(try makeSession(.quanpin))
        type("nihaoma", s)
        let i = try XCTUnwrap(s.candidates.firstIndex { $0.text == "你好" && $0.kind == .prefix })
        XCTAssertLessThan(s.candidates[i].covered, 7)
        XCTAssertNil(s.select(i))
        XCTAssertEqual(s.confirmed, "你好")
        XCTAssertEqual(s.pendingSyllables, ["ma"])
        XCTAssertTrue(["吗", "妈", "马", "嘛"].contains(s.candidates.first?.text ?? ""), "得到的是 \(s.candidates.first?.text ?? "nil")")
        let rest = try XCTUnwrap(s.candidates.first?.text)
        XCTAssertEqual(s.select(0), "你好" + rest)
        XCTAssertFalse(s.isComposing)
    }

    /// 词库里没有的词要逐字选：飞猪 = fw（fei）+ vu（zhu）。选完「飞」以后，「猪」必须还在候选里。
    /// 回归：以前每个读音只留权重前 6 的同音字，zhu 剩下 住主注助著朱，「猪」选不到。
    func testSelectingCharactersOneByOneForWordOutsideDictionary() throws {
        let s = try XCTUnwrap(try makeSession(.flypy))
        type("fwvu", s)
        let fei = try XCTUnwrap(s.candidates.firstIndex { $0.text == "飞" && $0.kind == .prefix }, "「飞」应作为只覆盖前缀的候选出现")
        XCTAssertNil(s.select(fei))
        XCTAssertEqual(s.confirmed, "飞")
        let all = s.candidates(from: 0, limit: 200).map(\.text)
        XCTAssertTrue(all.contains("猪"), "剩余 vu 的候选里没有「猪」，实际: \(all.prefix(30))")
        // 单个音节的同音字要成批给全，不能被纠错候选挤掉
        XCTAssertTrue(all.prefix(20).contains("猪"), "「猪」应排在靠前的位置，实际: \(all.prefix(20))")
        let zhu = try XCTUnwrap(all.firstIndex { $0 == "猪" })
        XCTAssertEqual(s.select(zhu), "飞猪")
        XCTAssertFalse(s.isComposing)
        // 单独输入一个音节也是一样
        type("vu", s)
        XCTAssertTrue(s.candidates(from: 0, limit: 20).map(\.text).contains("猪"))
        s.clear()
    }

    // MARK: 英文

    /// 中文状态不切换输入法直接打英文：hello、good 排第一，也是拼音的短词（he、ma）仍然中文在前
    func testEnglishWordsAppearAmongChineseCandidates() throws {
        let s = try XCTUnwrap(try makeSession(.flypy))
        XCTAssertTrue(s.engine.englishDictionary != nil, "英文词典没加载")
        type("hello", s)
        XCTAssertEqual(s.candidates.first?.text, "hello")
        XCTAssertEqual(s.select(0), "hello")
        XCTAssertFalse(s.isComposing)
        // 选英文词和选中文词走同一条路：整段输入一起上屏
        type("ok", s)
        let ok = try XCTUnwrap(s.candidates.firstIndex { $0.text == "ok" })
        XCTAssertLessThan(ok, 3)
        XCTAssertEqual(s.select(ok), "ok")
        // 这些更像拼音：中文在前，英文词也在候选里
        for (keys, first) in [("he", "和"), ("ma", "吗"), ("fw", "飞")] {
            type(keys, s)
            XCTAssertEqual(s.candidates.first?.text, first, keys)
            // 英文词和原样字母是同一个文字，列表里只留一个（排在英文词该在的位置）
            let i = s.candidates.firstIndex { $0.text == keys }
            XCTAssertNotNil(i, "\(keys) 的英文词应在候选里")
            XCTAssertLessThan(i ?? 999, 40, "\(keys) 的英文词应排在靠前的位置")
            s.clear()
        }
        // 拼音输入不被英文干扰
        type("nihc", s)
        XCTAssertEqual(s.candidates.first?.text, "你好")
        s.clear()
    }

    /// 英文状态只用英文这一半：打错的词（teh）给出 the，打到一半（hel）给出 help、hello 这样的补全
    func testEnglishOnlyDecodingCorrectsAndCompletes() throws {
        guard let engine = try makeSession(.flypy)?.engine else { throw XCTSkip("词典未构建") }
        func words(_ keys: String) -> [String] { engine.decodeEnglish(keys.map { TypedKey($0) }).map(\.text) }
        XCTAssertEqual(words("teh").first, "the")
        XCTAssertTrue(words("helllo").contains("hello"), words("helllo").debugDescription)
        XCTAssertTrue(words("hel").prefix(6).contains("hello"), words("hel").debugDescription)
        XCTAssertEqual(words("hello").first, "hello")
        // 按在键中心时没有邻键信息，不按替换去改；按在 g 和 h 之间才按邻键纠成 hello
        let g = try XCTUnwrap(engine.layout.first { $0.label == "g" }), h = try XCTUnwrap(engine.layout.first { $0.label == "h" })
        let between = CGPoint(x: (g.frame.midX + h.frame.midX) / 2, y: g.frame.midY)
        let sloppy = "gello".map { $0 == "g" ? TypedKey("g", point: between) : TypedKey($0) }
        XCTAssertEqual(engine.decodeEnglish(sloppy).first?.text, "hello")
        XCTAssertEqual(engine.decodeEnglish("gello".map { TypedKey($0) }).first?.text, "ello")
        // 分词符不是字母，不出英文候选
        XCTAssertTrue(engine.decodeEnglish([TypedKey("'")]).isEmpty)
    }

    /// 一个读音的同音字全部列为候选：yi 有上百个，排在最后的生僻字也要能选到
    func testEveryCharacterOfASyllableIsListed() throws {
        let s = try XCTUnwrap(try makeSession(.flypy))
        type("yi", s)
        let all = s.candidates(from: 0, limit: 1000)
        let literal = all.filter { $0.pinyin == "yi" && $0.isLiteral && $0.text.count == 1 }
        XCTAssertGreaterThanOrEqual(literal.count, 120, "yi 的同音字只有 \(literal.count) 个")
        for rare in ["懿", "弋", "肄", "旖"] {
            XCTAssertTrue(literal.map(\.text).contains(rare), "缺「\(rare)」")
        }
        // 候选是分页取的，从后面一页取不能重复、不能漏
        XCTAssertEqual(s.candidates(from: 100, limit: 100).count, 100)
        XCTAssertNotEqual(s.candidates(from: 0, limit: 1).first?.text, s.candidates(from: 1, limit: 1).first?.text)
        s.clear()
    }

    /// 只覆盖前缀的常用单字排在纠错词和补全词前面：输入「飞猪」的按键，「飞」不用翻页就能选到
    func testCommonPrefixCharacterRanksBeforeCorrections() throws {
        let s = try XCTUnwrap(try makeSession(.flypy))
        type("fwvu", s)
        let top = s.candidates(from: 0, limit: 6).map(\.text)
        XCTAssertTrue(top.contains("飞"), "「飞」应排在前几位，实际: \(top)")
        s.clear()
        // 完整覆盖输入的常用词仍然排第一
        type("nihc", s)
        XCTAssertEqual(s.candidates.first?.text, "你好")
        s.clear()
    }

    func testSeparatorSplitsSegments() throws {
        let s = try XCTUnwrap(try makeSession(.quanpin))
        type("xi'an", s)
        XCTAssertEqual(s.confirmed, "")
        XCTAssertEqual(s.pendingSyllables, ["xi", "an"])
        XCTAssertEqual(s.segments.map(\.count), [2, 2])
        // 候选只是第一段的
        let xi = try XCTUnwrap(s.candidates.first?.text)
        XCTAssertEqual(s.candidates.first?.covered, 2)
        XCTAssertNil(s.select(0))
        XCTAssertEqual(s.confirmed, xi)
        XCTAssertEqual(s.pendingSyllables, ["an"])
        let an = try XCTUnwrap(s.candidates.first?.text)
        XCTAssertEqual(s.select(0), xi + an)
        XCTAssertFalse(s.isComposing)

        // 原样上屏：已选定的字 + 剩下的字母，分词符去掉
        type("xi'an", s)
        XCTAssertNil(s.select(0))
        XCTAssertEqual(s.confirmed, xi)
        XCTAssertEqual(s.commitRaw(), xi + "an")
        XCTAssertFalse(s.isComposing)

        // 开头、连续的分词符不生效
        type("'n''i", s)
        XCTAssertEqual(s.segments.map(\.count), [1, 1])
        XCTAssertEqual(s.commitRaw(), "ni")
    }

    func testBackspaceRemovesKeysThenRestoresSelectedWord() throws {
        let s = try XCTUnwrap(try makeSession(.quanpin))
        type("nihao", s)
        XCTAssertTrue(s.deleteBackward())
        XCTAssertEqual(s.pendingSyllables, ["ni", "ha"])
        XCTAssertEqual(s.commitRaw(), "niha")
        XCTAssertFalse(s.deleteBackward(), "没在组字时退格返回 false")

        // 选了开头的词之后按键删光，再退格把这个词退回成按键
        type("nihaoma", s)
        let i = try XCTUnwrap(s.candidates.firstIndex { $0.kind == .prefix }, "没有只覆盖开头的候选")
        let picked = s.candidates[i].text
        let covered = s.candidates[i].covered
        XCTAssertNil(s.select(i))
        XCTAssertEqual(s.confirmed, picked)
        XCTAssertEqual(s.keys.count, 7 - covered)
        while !s.keys.isEmpty { XCTAssertTrue(s.deleteBackward()) }
        XCTAssertEqual(s.confirmed, picked)
        XCTAssertTrue(s.deleteBackward())
        XCTAssertEqual(s.confirmed, "")
        // 退回去的是这个词原来的按键，不是整段输入
        XCTAssertEqual(s.keys.map(\.key), Array("nihaoma".prefix(covered)).map { $0 })

        // 分词符前面的按键删掉后，末尾的分词符一起清掉
        s.clear()
        type("xi'an", s)
        _ = s.deleteBackward()
        XCTAssertEqual(s.commitRaw(), "xia")
    }

    func testCorrectionSwitch() throws {
        let s = try XCTUnwrap(try makeSession(.flypy))
        // 小鹤「提高」应为 tigc，故意按成邻键 v
        type("tigv", s)
        XCTAssertEqual(s.candidates.first?.text, "提高")
        XCTAssertFalse(s.candidates[0].isLiteral)
        s.clear()
        s.correction = false
        type("tigv", s)
        XCTAssertTrue(s.candidates.allSatisfy(\.isLiteral))
        XCTAssertTrue(s.candidates.contains { $0.kind == .raw && $0.text == "tigv" })
        s.clear()
        s.correction = true
        type("tigv", s)
        XCTAssertEqual(s.candidates.first?.text, "提高")
    }

    func testUnknownLetterGivesRawCandidate() throws {
        let s = try XCTUnwrap(try makeSession(.quanpin))
        type("v", s)
        XCTAssertEqual(s.candidates.map(\.text), ["v"])
        XCTAssertEqual(s.select(0), "v")
        type("nihao", s)
        XCTAssertEqual(s.candidates(from: 1, limit: 2).count, 2)
        XCTAssertEqual(s.candidates(from: 1, limit: 0), [])
        XCTAssertEqual(s.candidates(from: -1, limit: 2), [])
    }

    func testTapPointsReachTheSpatialModel() throws {
        let s = try XCTUnwrap(try makeSession(.quanpin))
        // 想按 n，手指落在 n 与 b 的交界处（hitKey 仍是 n）
        let n = try XCTUnwrap(s.engine.layout.first { $0.label == "n" })
        let b = try XCTUnwrap(s.engine.layout.first { $0.label == "b" })
        XCTAssertEqual(n.frame.minY, b.frame.minY, accuracy: 0.5)
        XCTAssertEqual(n.frame.minX, b.frame.maxX, accuracy: 0.5)
        let edge = CGPoint(x: n.frame.minX, y: n.frame.midY)
        s.type(TypedKey("n", point: edge))
        type("ihao", s)
        XCTAssertTrue(s.candidates.contains { $0.text == "你好" })
        let alts = s.engine.alternatives(for: TypedKey("n", point: edge))
        XCTAssertTrue(alts.contains { $0.key == "n" })
        XCTAssertTrue(alts.contains { $0.key == "b" })
    }
}
