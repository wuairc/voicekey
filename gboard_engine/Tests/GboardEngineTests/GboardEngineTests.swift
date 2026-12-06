import XCTest
import CoreGraphics
@testable import GboardEngine

final class GboardEngineTests: XCTestCase {
    /// 词典是构建产物（已被 .gitignore 忽略），不存在时跳过依赖它的测试。
    private func makeEngine(mode: PinyinMode) throws -> PinyinEngine? {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dict = root.appendingPathComponent("build/rime_ice_core.bin")
        guard FileManager.default.fileExists(atPath: dict.path) else { return nil }
        let table = root.appendingPathComponent("Sources/GboardEngine/Resources/pinyin_table.tsv")
        var config = EngineConfig()
        config.mode = mode
        let english = root.appendingPathComponent("build/english.bin")
        return try PinyinEngine(dictionaryURL: dict, tableURL: table,
                                englishURL: FileManager.default.fileExists(atPath: english.path) ? english : nil, config: config)
    }

    // MARK: 空间模型

    func testCentreTapPicksTheKeyWithZeroPenalty() {
        let keys = KeyboardLayout.qwerty()
        let model = SpatialModel(keys: keys)
        let f = keys.first { $0.label == "f" }!
        let alts = model.alternatives(at: CGPoint(x: f.frame.midX, y: f.frame.midY), hitKey: "f")
        XCTAssertEqual(alts.first?.key, "f")
        XCTAssertEqual(alts.first?.penalty ?? -1, 0, accuracy: 1e-5)
        XCTAssertTrue(alts.allSatisfy { $0.penalty >= 0 })
    }

    func testTapBetweenTwoKeysKeepsBothWithSensibleOrdering() {
        let keys = KeyboardLayout.qwerty()
        let model = SpatialModel(keys: keys)
        let g = keys.first { $0.label == "g" }!
        let h = keys.first { $0.label == "h" }!
        // 落在 g 与 h 的交界处，略偏向 h
        let p = CGPoint(x: h.frame.minX + 1, y: h.frame.midY)
        let alts = model.alternatives(at: p, hitKey: "g")
        XCTAssertEqual(alts.first?.key, "h")
        let gPenalty = alts.first { $0.key == "g" }?.penalty
        XCTAssertNotNil(gPenalty)
        XCTAssertLessThan(gPenalty!, 1.0, "交界处的邻键代价应当很小")
        // 远处的键不应出现
        XCTAssertFalse(alts.contains { $0.key == "p" })
    }

    func testLiteralKeyIsAlwaysPresent() {
        let keys = KeyboardLayout.qwerty()
        let model = SpatialModel(keys: keys)
        let q = keys.first { $0.label == "q" }!
        // 落点在 q 的右下角，系统判给了 q，但高斯更偏向 a
        let p = CGPoint(x: q.frame.maxX - 2, y: q.frame.maxY - 2)
        let alts = model.alternatives(at: p, hitKey: "q")
        XCTAssertTrue(alts.contains { $0.key == "q" })
    }

    // MARK: 词典

    func testDictionaryNavigationFindsKnownWords() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dictURL = root.appendingPathComponent("build/rime_ice_core.bin")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: dictURL.path), "请先运行 tools/build_dict.py")
        let dict = try PinyinDictionary(url: dictURL)
        let table = try PinyinTable(url: root.appendingPathComponent("Sources/GboardEngine/Resources/pinyin_table.tsv"))
        let ni = table.syllables.firstIndex(of: "ni")!
        let hao = table.syllables.firstIndex(of: "hao")!

        let r1 = dict.childRange(dict.rootRange, depth: 0, token: ni)
        XCTAssertFalse(r1.isEmpty)
        let r2 = dict.childRange(r1, depth: 1, token: hao)
        XCTAssertFalse(r2.isEmpty)
        let exact = dict.exactRange(r2, depth: 2)
        let entries = Array(exact)
        let words = entries.map(dict.word)
        XCTAssertTrue(words.contains("你好"), "ni hao 下应包含「你好」，实际: \(words.prefix(10))")
        XCTAssertTrue(entries.allSatisfy { dict.pinyin($0) == "ni hao" })
        // topEntries 返回的权重必须降序
        let top = dict.topEntries(in: exact, limit: 3)
        XCTAssertEqual(top.count, min(3, exact.count))
        XCTAssertTrue(zip(top, top.dropFirst()).allSatisfy { $0.0.logWeight >= $0.1.logWeight })
    }

    // MARK: 解码

    func testFlypyDecodesExactInput() throws {
        guard let engine = try makeEngine(mode: .flypy) else { throw XCTSkip("词典未构建") }
        // 你好 = ni + hc（hao 的韵母 ao 在小鹤里是 c）
        let c = engine.decode(letters: "nihc")
        XCTAssertEqual(c.first?.text, "你好")
        XCTAssertEqual(c.first?.isLiteral, true)
        XCTAssertTrue(c.contains { $0.kind == .raw && $0.text == "nihc" })
    }

    func testQuanpinDecodesExactInput() throws {
        guard let engine = try makeEngine(mode: .quanpin) else { throw XCTSkip("词典未构建") }
        XCTAssertEqual(engine.decode(letters: "nihao").first?.text, "你好")
        XCTAssertEqual(engine.decode(letters: "zhongguo").first?.text, "中国")
    }

    func testNoInversionWhenTypingIsExact() throws {
        for mode in [PinyinMode.flypy, .quanpin] {
            guard let engine = try makeEngine(mode: mode) else { throw XCTSkip("词典未构建") }
            let table = try PinyinTable(url: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/GboardEngine/Resources/pinyin_table.tsv"))
            let dict = engine.dictionary
            var checked = 0
            // 取权重最高的若干 2 字词，零误差输入它们，第一名的音节必须与输入完全一致
            for entry in dict.topEntries(in: dict.rootRange, limit: 3000) {
                let text = dict.word(entry.entry)
                guard text.count == 2, dict.tokenLength(entry.entry) == 2,
                      text.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) else { continue }
                var letters = ""
                for d in 0..<2 {
                    let t = dict.token(entry.entry, d)!
                    letters += mode == .flypy ? (table.flypyCodes[t].first ?? table.syllables[t]) : table.syllables[t]
                }
                guard letters.allSatisfy({ $0.isLetter && $0.isASCII }) else { continue }
                let top = engine.decode(letters: letters).first
                XCTAssertEqual(top?.pinyin, dict.pinyin(entry.entry), "\(mode.rawValue) 输入 \(letters) 时第一名被纠错成了别的词")
                XCTAssertEqual(top?.isLiteral, true)
                checked += 1
            }
            XCTAssertGreaterThan(checked, 200, "\(mode.rawValue) 实际检查了 \(checked) 个词")
        }
    }

    func testRawCandidateIsAlwaysAvailableAtSecondPlace() throws {
        guard let engine = try makeEngine(mode: .flypy) else { throw XCTSkip("词典未构建") }
        let c = engine.decode(letters: "vvvv")
        XCTAssertGreaterThanOrEqual(c.count, 2)
        XCTAssertEqual(c[1].kind, .raw)
        XCTAssertEqual(c[1].text, "vvvv")
    }
}
