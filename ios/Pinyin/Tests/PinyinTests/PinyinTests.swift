import XCTest
@testable import Pinyin

final class PinyinTests: XCTestCase {
    static let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PinyinTests-\(UUID().uuidString)")
    var engine: PinyinEngine!

    override func setUpWithError() throws {
        engine = try PinyinEngine.start(userDirectory: Self.dir)
        engine.clearLearning()
    }

    private func session(_ layout: PinyinLayout, _ keys: String = "") -> PinyinSession {
        let s = PinyinSession(engine: engine, layout: layout)
        keys.forEach(s.type)
        return s
    }

    private func index(of text: String, in s: PinyinSession, file: StaticString = #filePath, line: UInt = #line) throws -> Int {
        try XCTUnwrap(s.candidates.firstIndex { $0.text == text }, "\(text) 不在 \(s.candidates.map(\.text))", file: file, line: line)
    }

    func testDataBoundToEngineVersion() {
        XCTAssertEqual(engine.version, "1.17.0")
    }

    // MARK: 全拼

    func testQwertyTypeAndCommit() {
        let s = session(.qwerty, "nihao")
        XCTAssertTrue(s.isComposing)
        XCTAssertEqual(s.input, "nihao")
        XCTAssertEqual(s.pending, "ni hao")
        XCTAssertEqual(s.candidates.first?.text, "你好")
        XCTAssertEqual(s.select(0), "你好")
        XCTAssertFalse(s.isComposing)
        XCTAssertTrue(s.candidates.isEmpty)
    }

    func testQwertyIgnoresOtherKeys() {
        let s = session(.qwerty, "'2N")
        XCTAssertFalse(s.isComposing)
        "xi'an".forEach(s.type)
        XCTAssertEqual(s.input, "xi'an")
        XCTAssertEqual(s.candidates.first?.text, "西安")
    }

    func testQwertyPartialSelect() throws {
        let s = session(.qwerty, "nihao")
        XCTAssertNil(s.select(try index(of: "你", in: s)))
        XCTAssertEqual(s.confirmed, "你")
        XCTAssertEqual(s.pending, "hao")
        XCTAssertEqual(s.composition, "你hao")
        XCTAssertEqual(s.candidates.first?.text, "好")
        XCTAssertEqual(s.select(0), "你好")
    }

    func testQwertyDelete() throws {
        let s = session(.qwerty, "nihao")
        XCTAssertNil(s.select(try index(of: "你", in: s)))
        s.deleteBackward()
        XCTAssertEqual(s.input, "niha")
        XCTAssertEqual(s.confirmed, "你", "删未选定部分不影响已选的字")
        s.deleteBackward(); s.deleteBackward()
        XCTAssertEqual(s.input, "ni")
        s.deleteBackward(); s.deleteBackward()
        XCTAssertFalse(s.isComposing)
        XCTAssertEqual(s.composition, "")
        XCTAssertFalse(s.deleteBackward())
    }

    func testQwertyCommitRaw() throws {
        let s = session(.qwerty, "nihao")
        XCTAssertEqual(s.commitRaw(), "nihao")
        XCTAssertFalse(s.isComposing)
        "nihao".forEach(s.type)
        XCTAssertNil(s.select(try index(of: "你", in: s)))
        XCTAssertEqual(s.commitRaw(), "你hao")
        XCTAssertFalse(s.isComposing)
    }

    func testQwertyPaging() {
        let s = session(.qwerty, "shi")
        XCTAssertEqual(s.candidates.count, 20)
        XCTAssertFalse(s.previousPage())
        let first = s.candidates
        XCTAssertTrue(s.nextPage())
        XCTAssertEqual(s.pageIndex, 1)
        XCTAssertNotEqual(s.candidates, first)
        let second = s.candidates[2].text
        XCTAssertTrue(s.previousPage())
        XCTAssertEqual(s.candidates, first)
        s.nextPage()
        XCTAssertEqual(s.select(2), second, "选第二页的词")
    }

    func testQwertyLastPage() {
        let s = session(.qwerty, "zhongguorenmin")
        var pages = 0
        while s.nextPage() { pages += 1 }
        XCTAssertTrue(s.isLastPage)
        XCTAssertFalse(s.nextPage())
        XCTAssertEqual(s.pageIndex, pages)
    }

    func testQwertyLearningAndClear() throws {
        let s = session(.qwerty, "shi")
        let original = try XCTUnwrap(s.candidates.first?.text)
        // 取第二位（词频接近首位）来验证学习能把它顶上来；取太靠后的生僻词本身词频太低，学两次也上不来
        let word = s.candidates[1].text
        for _ in 0..<2 {
            s.clear(); "shi".forEach(s.type)
            XCTAssertEqual(s.select(try index(of: word, in: s)), word)
        }
        "shi".forEach(s.type)
        XCTAssertEqual(s.candidates.first?.text, word, "选两次后排到首位")
        let files = try FileManager.default.contentsOfDirectory(atPath: engine.userDirectory.path)
        XCTAssertTrue(files.contains("vk.userdb"), "学习存在键盘自己的目录：\(files)")

        engine.clearLearning()
        s.clear(); "shi".forEach(s.type)
        XCTAssertEqual(s.candidates.first?.text, original, "清除学习后恢复")
    }

    // MARK: 九宫格

    func testT9TypeAndCommit() {
        let s = session(.t9, "64426")
        XCTAssertEqual(s.candidates.first?.text, "你好")
        XCTAssertEqual(s.candidates.first?.comment, "ni hao")
        XCTAssertEqual(s.select(0), "你好")
        XCTAssertFalse(s.isComposing)
    }

    func testT9IgnoresOtherKeys() {
        let s = session(.t9, "'01a")
        XCTAssertFalse(s.isComposing)
    }

    func testT9PinyinOptions() {
        let s = session(.t9, "64426")
        let o = s.pinyinOptions
        XCTAssertEqual(Set(o.prefix(2)), ["ni", "mi"], "\(o)")
        XCTAssertEqual(Array(o.suffix(3)), ["o", "m", "n"], "单字母音节在前、补的首字母在后：\(o)")
        XCTAssertEqual(o.count, Set(o).count, "无重复")
    }

    func testT9PickNarrowsCandidates() {
        let s = session(.t9, "64426")
        s.pickPinyin("mi")
        XCTAssertEqual(s.input, "mi'426")
        XCTAssertFalse(s.candidates.isEmpty)
        for c in s.candidates { XCTAssertTrue(c.comment.hasPrefix("mi"), "\(c)") }
        XCTAssertTrue(s.pinyinOptions.contains("hao"))
        XCTAssertTrue(s.pinyinOptions.contains("gan"))
        s.pickPinyin("gan")
        XCTAssertEqual(s.input, "mi'gan'")
        XCTAssertTrue(s.pinyinOptions.isEmpty)
        for c in s.candidates { XCTAssertTrue(c.comment.hasPrefix("mi"), "\(c)") }
        XCTAssertTrue(s.candidates.contains { $0.comment == "mi gan" }, "\(s.candidates)")
        s.pickPinyin("zzz")
        XCTAssertEqual(s.input, "mi'gan'", "不在左侧列表里的拼音不接受")
    }

    func testT9DeleteRevertsPick() {
        let s = session(.t9, "64426")
        s.pickPinyin("ni")
        s.pickPinyin("hao")
        XCTAssertEqual(s.input, "ni'hao'")
        s.deleteBackward()
        XCTAssertEqual(s.input, "ni'42", "删最后一键，已选拼音退回数字")
        XCTAssertTrue(s.pinyinOptions.contains("ha"))
        s.deleteBackward(); s.deleteBackward()
        XCTAssertEqual(s.input, "ni'")
        s.deleteBackward()
        XCTAssertEqual(s.input, "6")
        s.deleteBackward()
        XCTAssertFalse(s.isComposing)
        XCTAssertFalse(s.deleteBackward())
    }

    func testT9Separator() {
        let s = session(.t9, "6''4")
        XCTAssertEqual(s.input, "6'4")
        XCTAssertEqual(s.pinyinOptions.first.map { T9.digits($0) }, "6")
        s.deleteBackward()
        XCTAssertEqual(s.input, "6'")
    }

    func testT9PartialSelectThenPick() throws {
        let s = session(.t9, "64426")
        XCTAssertNil(s.select(try index(of: "你", in: s)))
        XCTAssertEqual(s.confirmed, "你")
        XCTAssertTrue(s.pinyinOptions.contains("hao"), "左侧拼音跟着未选定部分走：\(s.pinyinOptions)")
        XCTAssertFalse(s.pinyinOptions.contains("ni"))
        s.pickPinyin("hao")
        XCTAssertEqual(s.input, "64hao'")
        XCTAssertEqual(s.confirmed, "你", "选拼音不影响已选的字")
        XCTAssertEqual(s.candidates.first?.text, "好")
        XCTAssertEqual(s.select(0), "你好")
    }

    func testDeleteReopensSelectedWords() throws {
        let s = session(.t9, "6442694664486736")
        XCTAssertNil(s.select(try index(of: "你好", in: s)))
        XCTAssertNil(s.select(try index(of: "中国", in: s)))
        "736".forEach { _ in s.deleteBackward() }
        XCTAssertEqual(s.confirmed, "你好", "删光数字后先退回最后选的词")
        XCTAssertEqual(s.candidates.first?.text, "中国")
        "94664486".forEach { _ in s.deleteBackward() }
        XCTAssertEqual(s.confirmed, "")
        XCTAssertEqual(s.candidates.first?.text, "你好")
        let q = session(.qwerty, "nihao")
        XCTAssertNil(q.select(try index(of: "你", in: q)))
        "hao".forEach { _ in q.deleteBackward() }
        XCTAssertEqual(q.confirmed, "")
        XCTAssertEqual(q.candidates.first?.text, "你", "不会停在只剩已选字、没有候选的状态")
    }

    func testT9CommitRaw() {
        let s = session(.t9, "64426")
        s.pickPinyin("ni")
        XCTAssertEqual(s.preedit.picked, ["ni"])
        XCTAssertEqual(s.preedit.guess, ["hao"], "数字按首选的拼音注释还原")
        XCTAssertEqual(s.commitRaw(), "nihao", "确认上屏预览里的字母")
    }

    func testPreedit() {
        // 开着邻键纠错时 anh 被当成 ang 的近似拼写，pending 保持原样；关掉纠错才按音节拆
        let q = session(.qwerty, "xi'anh")
        XCTAssertEqual(q.preedit.guess, ["xi", "anh"])
        engine.correction = false
        XCTAssertEqual(session(.qwerty, "xi'anh").preedit.guess, ["xi", "an", "h"])
        engine.correction = true
        let t = session(.t9, "94664")
        XCTAssertEqual(T9.digits(t.preedit.guess.joined()), "94664", "\(t.preedit)")
        var syl = ["zhong", "guo"][...]
        XCTAssertEqual(T9.spell("94664486", &syl), ["zhong", "guo"])
        var miss = ["zhong"][...]
        XCTAssertEqual(T9.spell("9448", &miss), ["z", "g", "g", "t"], "注释对不上或用完后取按键首字母")
        var abbr = ["nan", "hao"][...]
        XCTAssertEqual(T9.spell("64", &abbr), ["n", "h"])
        var part = ["zhong"][...]
        XCTAssertEqual(T9.spell("946", &part), ["zho"])
    }

    func testCandidatesAcrossPages() {
        let s = session(.qwerty, "shi")
        let first = s.candidates
        let all = s.candidates(from: 0, limit: 50)
        XCTAssertEqual(all.count, 50)
        XCTAssertEqual(Array(all.prefix(20)), first)
        XCTAssertEqual(s.pageIndex, 0, "读取不翻页")
        XCTAssertEqual(s.candidates(from: 30, limit: 5), Array(all[30..<35]))
        XCTAssertEqual(s.select(absolute: 33), all[33].text)
        XCTAssertFalse(s.isComposing)
    }

    func testT9PagingAndLearning() throws {
        let s = session(.t9, "744")
        XCTAssertTrue(s.nextPage())
        XCTAssertEqual(s.pageIndex, 1)
        XCTAssertTrue(s.previousPage())
        let word = s.candidates[6].text
        for _ in 0..<2 {
            s.clear(); "744".forEach(s.type)
            XCTAssertEqual(s.select(try index(of: word, in: s)), word)
        }
        "744".forEach(s.type)
        XCTAssertEqual(s.candidates.first?.text, word)
        engine.clearLearning()
        s.clear(); "744".forEach(s.type)
        XCTAssertNotEqual(s.candidates.first?.text, word)
    }

    // MARK: 纯函数

    func testKeyLatency() {
        let clock = ContinuousClock()
        let pinyin = "zhonghuarenmingongheguo"
        for (layout, keys) in [(PinyinLayout.qwerty, pinyin), (.t9, T9.digits(pinyin))] {
            let s = session(layout)
            let ms = keys.map { k in clock.measure { s.type(k) } / .milliseconds(1) }
            print("\(layout) 每键毫秒 \(ms.map { String(format: "%.1f", $0) })，中位 \(String(format: "%.1f", ms.sorted()[ms.count / 2]))，首选 \(s.candidates.first?.text ?? "")")
            XCTAssertLessThan(ms.max()!, 100)
        }
    }

    /// 按错一个相邻键也能打出常用词；纠错的单字不压过词组和拼对的字，选词按显示顺序
    func testT9NeighborKeyCorrection() throws {
        for (keys, word) in [("5394", "可以"), ("9424", "一次"), ("84", "提"), ("64426", "你好"), ("64436", "你很")] {
            XCTAssertEqual(session(.t9, keys).candidates.first?.text, word, "拼对的 \(keys) 不被纠错抢先")
        }
        let s = session(.t9, "5694")  // koyi
        XCTAssertEqual(s.candidates.first?.text, "可以", "\(s.candidates.prefix(5).map(\.text))")
        XCTAssertEqual(s.preedit.guess, ["ke", "yi"])
        let second = s.candidates[1].text
        XCTAssertEqual(s.candidates(from: 0, limit: 2).map(\.text), ["可以", second])
        XCTAssertEqual(s.select(0), "可以")
        "5694".forEach(s.type)
        XCTAssertEqual(s.select(absolute: 1), second)
    }

    func testT9Tokens() {
        let input = "ni'64'4hao'"
        let tokens = T9Token.parse(input)
        XCTAssertEqual(tokens, [.pick("ni"), .digits("64"), .separator, .digits("4"), .pick("hao")])
        XCTAssertEqual(T9Token.join(tokens), input)
        XCTAssertEqual(T9.digits("zhuang"), "948264")
    }

    // MARK: 双拼 / 邻键纠错

    func testShuangpinNiHao() {
        XCTAssertEqual(session(.shuangpin("flypy"), "nihc").candidates.first?.text, "你好")
    }

    func testShuangpinZhongGuo() {
        XCTAssertEqual(session(.shuangpin("flypy"), "vsgo").candidates.first?.text, "中国")
    }

    /// 七个双拼方案都能建会话、出候选（de 的拼写在所有方案里都一样）
    func testShuangpinSchemes() {
        for scheme in ["flypy", "zrm", "mspy", "abc", "ziguang", "jiajia", "sogou"] {
            let s = session(.shuangpin(scheme), "de")
            XCTAssertTrue(s.candidates.prefix(5).contains { $0.text == "的" }, "\(scheme): \(s.candidates.prefix(6).map(\.text))")
        }
    }

    /// ≤2 个字母（双拼单字）不跑纠错：hi 不该被纠成 ni
    func testShortInputSkipsCorrection() {
        let short = session(.shuangpin("flypy"), "hi")
        XCTAssertFalse(short.candidates.contains { $0.text == "你" }, "\(short.candidates.map(\.text))")
        let long = session(.shuangpin("flypy"), "hihc")
        XCTAssertTrue(long.candidates.prefix(3).contains { $0.text == "你好" }, "\(long.candidates.prefix(6).map(\.text))")
    }

    /// 两字词按正确拼音打，首选必须是它自己（不能被纠错抢走）
    func testTwoCharWordsFirstCandidate() {
        let words: [(String, String)] = [
            ("nihao", "你好"), ("zhongguo", "中国"), ("women", "我们"), ("shenme", "什么"),
            ("shijian", "时间"), ("wenti", "问题"), ("xianzai", "现在"), ("zhidao", "知道"),
            ("yinwei", "因为"), ("suoyi", "所以"), ("danshi", "但是"), ("ruguo", "如果"),
            ("meiyou", "没有"), ("yige", "一个"), ("zhege", "这个"), ("shihou", "时候"),
            ("gongzuo", "工作"), ("xuexi", "学习"), ("shenghuo", "生活"), ("pengyou", "朋友"),
            ("xihuan", "喜欢"), ("kuaile", "快乐"), ("piaoliang", "漂亮"), ("shurufa", "输入法"),
            ("jianpan", "键盘"), ("zhongwen", "中文"), ("pinyin", "拼音"), ("hanyu", "汉语"),
        ]
        for (code, word) in words {
            let s = session(.qwerty, code)
            XCTAssertEqual(s.candidates.first?.text, word, "\(code) 首选不是 \(word)：\(s.candidates.prefix(5).map(\.text))")
        }
    }

    /// 两字词的邻键纠错仍然生效（短输入保留纠错）；拼写恰好是另一个生僻词时它会在前面，纠错词仍应在候选里
    func testShortTypoStillCorrects() {
        let s = session(.qwerty, "bihao")  // 想打 nihao，b 按成 n 的邻键
        XCTAssertTrue(s.candidates.prefix(6).contains { $0.text == "你好" }, "\(s.candidates.prefix(6).map(\.text))")
    }

    /// 单音节精确输入不能被邻键纠错抢走首选（ji 的第一位曾经变成「一」，ni 变成「级」）
    func testSingleSyllableExactBeatsCorrection() {
        let ji = session(.qwerty, "ji")
        XCTAssertNotEqual(ji.candidates.first?.text, "一", "\(ji.candidates.prefix(5).map(\.text))")
        XCTAssertTrue(ji.candidates.prefix(3).contains { $0.text == "级" }, "\(ji.candidates.prefix(5).map(\.text))")
        let ni = session(.qwerty, "ni")
        XCTAssertNotEqual(ni.candidates.first?.text, "级", "\(ni.candidates.prefix(5).map(\.text))")
        XCTAssertTrue(ni.candidates.prefix(3).contains { $0.text == "你" }, "\(ni.candidates.prefix(5).map(\.text))")
    }

    /// n 误按成 h（垂直邻键），hihc 要出「你好」，而且不出现整句乱拼（慢好 之类）
    func testShuangpinNeighborCorrection() {
        let s = session(.shuangpin("flypy"), "hihc")
        let top = s.candidates.prefix(3).map(\.text)
        XCTAssertTrue(top.contains("你好"), "\(s.candidates.prefix(6).map(\.text))")
        XCTAssertFalse(s.candidates.prefix(3).contains { $0.text.count == 2 && $0.text.hasSuffix("好") && !["你好", "不好", "一号"].contains($0.text) },
                       "不该出现非词的整句组合：\(s.candidates.prefix(6).map(\.text))")
    }

    /// 关掉纠错后不再出「你好」
    func testCorrectionCanBeDisabled() {
        engine.correction = false
        defer { engine.correction = true }
        let s = session(.shuangpin("flypy"), "hihc")
        XCTAssertFalse(s.candidates.contains { $0.text == "你好" }, "\(s.candidates.prefix(6).map(\.text))")
        // 九宫格纠错（mergeFixes）也受这个开关控制
        let t = session(.t9, "5694")
        XCTAssertNotEqual(t.candidates.first?.text, "可以", "\(t.candidates.prefix(6).map(\.text))")
    }

    /// 纠错开关后台写 / 主线程读的并发；配 `swift test --sanitize=thread` 检查数据竞争
    func testCorrectionToggleUnderTyping() {
        let e = engine!
        let s = PinyinSession(engine: e, layout: .qwerty)
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            if i == 0 {
                for _ in 0..<2000 { e.correction.toggle() }
            } else {
                for _ in 0..<200 { s.type("n"); _ = s.candidates; s.clear() }
            }
        }
        e.correction = true
    }

    func testOpenStart() {
        XCTAssertEqual(PinyinSession.openStart(input: "nihao", pending: "hao"), 2)
        XCTAssertEqual(PinyinSession.openStart(input: "ni'64", pending: "64"), 3)
        XCTAssertEqual(PinyinSession.openStart(input: "nihao", pending: "ni hao"), 0)
    }
}
