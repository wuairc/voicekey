import XCTest
import UIKit

@MainActor
final class ModernPadTests: XCTestCase {
    private final class Touch: UITouch {
        var point: CGPoint = .zero
        override func location(in view: UIView?) -> CGPoint { point }
    }

    private func pad(zh: Bool = true, page: KeyPad.Page = .abc, globe: Bool = false) -> ModernPad {
        let pad = ModernPad(frame: CGRect(x: 0, y: 0, width: 390, height: 216))
        pad.set(KeyPad.Spec(zh: zh, page: page, globe: globe))
        // 数字页样式是用户设置，测试里固定从单排开始，避免真机上保存的九宫格影响断言
        if page == .num { pad.numGrid = false }
        pad.layoutIfNeeded()
        return pad
    }

    private func key(_ pad: ModernPad, _ label: String) throws -> KeyButton {
        try XCTUnwrap(pad.keys.first { $0.accessibilityLabel == label }, "没有 \(label) 键")
    }

    /// 等长按计时器触发（0.38 秒）
    private func waitForHold() {
        let e = expectation(description: "hold")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { e.fulfill() }
        wait(for: [e], timeout: 3)
    }

    private func tracker(_ pad: ModernPad) throws -> UIGestureRecognizer {
        try XCTUnwrap(pad.gestureRecognizers?.first)
    }

    // MARK: 布局

    func testMainPageShowsCommaAndPeriodNextToSpace() throws {
        for (zh, comma, period) in [(true, "，", "。"), (false, ",", ".")] {
            let p = pad(zh: zh)
            let c = try key(p, comma), s = try key(p, "空格"), d = try key(p, period)
            XCTAssertLessThan(c.frame.maxX, s.frame.minX, "逗号在空格左边")
            XCTAssertLessThan(s.frame.maxX, d.frame.minX, "句号在空格右边")
            XCTAssertEqual(c.frame.midY, s.frame.midY, accuracy: 0.5)
            // 长按条的第一个符号显示在键的右上角
            XCTAssertEqual(c.hint, zh ? "、" : "'")
            XCTAssertEqual(d.hint, zh ? "？" : "?")
        }
    }

    func testBottomRowFollowsSystemOrder() throws {
        let p = pad()
        let rowY = try key(p, "空格").frame.midY
        let titles = p.keys.filter { abs($0.frame.midY - rowY) < 1 }.sorted { $0.frame.minX < $1.frame.minX }
            .map { $0.accessibilityLabel ?? "" }
        XCTAssertEqual(titles, ["123", "中英切换", "，", "空格", "。", "换行"])
        let g = pad(globe: true)
        let rowY2 = try key(g, "空格").frame.midY
        let withGlobe = g.keys.filter { abs($0.frame.midY - rowY2) < 1 }.sorted { $0.frame.minX < $1.frame.minX }
            .map { $0.accessibilityLabel ?? "" }
        XCTAssertEqual(withGlobe, ["123", "切换输入法", "中英切换", "，", "空格", "。", "换行"])
    }

    func testThirdRowHasShiftInBothLanguages() throws {
        for zh in [true, false] {
            let p = pad(zh: zh)
            let shift = try key(p, "大写")
            XCTAssertLessThan(shift.frame.minX, try key(p, "z").frame.minX, "Shift 在 z 左边")
            XCTAssertNil(p.keys.first { $0.accessibilityLabel == "'" })
        }
    }

    /// Shift 三态：关 / 一次大写 / 锁定，图标和字母大小随状态变
    func testShiftStatesChangeLetterLabels() throws {
        let p = pad()
        XCTAssertEqual(try key(p, "q").title(for: .normal), "q")
        XCTAssertEqual(try key(p, "大写").accessibilityValue, "关闭")
        p.set(KeyPad.Spec(shift: .once))
        XCTAssertEqual(try key(p, "q").title(for: .normal), "Q")
        XCTAssertEqual(try key(p, "大写").accessibilityValue, "下一个字母大写")
        p.set(KeyPad.Spec(shift: .locked))
        XCTAssertEqual(try key(p, "q").title(for: .normal), "Q")
        XCTAssertEqual(try key(p, "大写").accessibilityValue, "已锁定")
    }

    /// 单击 Shift 报 .shift；按住到时长只触发锁定回调，松手不再当单击
    func testShiftTapReportsKeyAndLongPressLocks() throws {
        let p = pad()
        var keys: [KeyPad.Key] = [], locks = 0
        p.onKey = { keys.append($0) }
        p.onTap = { k, _ in keys.append(k) }
        p.onShiftHold = { locks += 1 }
        let shift = try key(p, "大写")
        let t = Touch(), tr = try tracker(p), event = UIEvent()
        t.point = CGPoint(x: shift.frame.midX, y: shift.frame.midY)

        tr.touchesBegan([t], with: event)
        tr.touchesEnded([t], with: event)
        XCTAssertEqual(keys, [.shift])

        keys = []
        tr.touchesBegan([t], with: event)
        waitForHold()
        XCTAssertEqual(locks, 1, "长按触发锁定")
        tr.touchesEnded([t], with: event)
        XCTAssertTrue(keys.isEmpty, "长按松手不该再算一次单击")
        XCTAssertFalse(shift.isHighlighted)
    }

    func testNumberAndSymbolPages() throws {
        let num = pad(page: .num)
        for d in (1...9).map(String.init) + ["0"] { _ = try key(num, d) }
        for s in Symbols.zhNumberRow + Symbols.zhNumberPunct { _ = try key(num, s) }
        _ = try key(num, "#+=")
        _ = try key(num, "ABC")
        XCTAssertNil(num.keys.first { $0.accessibilityLabel == "中英切换" }, "数字页不放中/英")

        let sym = pad(page: .sym)
        for s in Symbols.zhSymbolRow1 + Symbols.zhSymbolRow2 + Symbols.zhSymbolPunct { _ = try key(sym, s) }
        _ = try key(sym, "123")
        _ = try key(sym, "ABC")

        // 英文数字页与系统键盘一致
        let en = pad(zh: false, page: .num)
        for s in Symbols.enNumberRow + Symbols.enNumberPunct { _ = try key(en, s) }
    }

    // MARK: 九宫格数字页

    /// 切到九宫格后：1–9 是 3×3 的大键，0 在 8 的正下方，两侧是常用符号
    func testNumberPageGridPlacesDigitsInThreeByThree() throws {
        let p = pad(page: .num)
        let stripDigit = try key(p, "5").frame.width
        p.numGrid = true
        p.layoutIfNeeded()
        let one = try key(p, "1"), two = try key(p, "2"), four = try key(p, "4")
        let five = try key(p, "5"), eight = try key(p, "8"), zero = try key(p, "0")
        XCTAssertEqual(one.frame.midY, two.frame.midY, accuracy: 0.5)
        XCTAssertGreaterThan(two.frame.minX, one.frame.maxX, "2 在 1 的右边")
        XCTAssertEqual(one.frame.minX, four.frame.minX, accuracy: 0.5)
        XCTAssertGreaterThan(four.frame.minY, one.frame.maxY, "4 在 1 的下面")
        XCTAssertEqual(zero.frame.midX, eight.frame.midX, accuracy: 0.5)
        XCTAssertGreaterThan(zero.frame.minY, eight.frame.maxY)
        XCTAssertGreaterThan(five.frame.width, stripDigit * 1.8, "九宫格的数字键明显更大")
        // 左列：- / #+=；右列：删除 。 ，；底行：ABC、切换、0、空格、换行
        for l in ["-", "/", "#+=", "删除", "。", "，", "ABC", "空格", "换行"] { _ = try key(p, l) }
        XCTAssertEqual(try key(p, "-").hint, "+")
        XCTAssertEqual(try key(p, "。").hint, "？")
        XCTAssertLessThan(try key(p, "-").frame.minX, one.frame.minX)
        XCTAssertGreaterThan(try key(p, "删除").frame.minX, two.frame.maxX)
        let rowY = try key(p, "空格").frame.midY
        let titles = p.keys.filter { abs($0.frame.midY - rowY) < 1 }.sorted { $0.frame.minX < $1.frame.minX }
            .map { $0.accessibilityLabel ?? "" }
        XCTAssertEqual(titles, ["ABC", "切到单排数字", "0", "空格", "换行"])
        // 底行的键从左到右排满，互不重叠
        let frames = p.keys.filter { abs($0.frame.midY - rowY) < 1 }.sorted { $0.frame.minX < $1.frame.minX }.map(\.frame)
        for (a, b) in zip(frames, frames.dropFirst()) { XCTAssertLessThanOrEqual(a.maxX, b.minX) }
        XCTAssertLessThanOrEqual(frames.last!.maxX, p.bounds.width - 2)

        let g = pad(zh: false, page: .num, globe: true)
        g.numGrid = true
        g.layoutIfNeeded()
        let rowY2 = try key(g, "空格").frame.midY
        let withGlobe = g.keys.filter { abs($0.frame.midY - rowY2) < 1 }.sorted { $0.frame.minX < $1.frame.minX }
            .map { $0.accessibilityLabel ?? "" }
        XCTAssertEqual(withGlobe, ["ABC", "切换输入法", "切到单排数字", "0", "空格", "换行"])
        for l in [".", ","] { _ = try key(g, l) }
        XCTAssertNil(g.keys.first { $0.accessibilityLabel == "。" })
    }

    /// 数字页的切换键：按一下换成另一种，并把结果报给外面
    func testNumberPageToggleSwitchesStyleAndReports() throws {
        let p = pad(page: .num)
        var reported: [Bool] = []
        p.persistNumGrid = { reported.append($0) }
        _ = try key(p, "#+=")
        try key(p, "切到九宫格数字").activate?()
        p.layoutIfNeeded()
        XCTAssertEqual(reported, [true])
        XCTAssertTrue(p.grid)
        try key(p, "切到单排数字").activate?()
        XCTAssertEqual(reported, [true, false])
        XCTAssertFalse(p.grid)
        for d in (1...9).map(String.init) + ["0"] { _ = try key(p, d) }
        for s in Symbols.zhNumberRow + Symbols.zhNumberPunct { _ = try key(p, s) }
        // 主页面、符号页没有切换键
        XCTAssertNil(pad().keys.first { $0.accessibilityIdentifier == "数字键盘样式" })
        XCTAssertNil(pad(page: .sym).keys.first { $0.accessibilityIdentifier == "数字键盘样式" })
    }

    /// 手指点九宫格上的 123 键（切到单排数字）：要真的切换，并且不再把「翻到数字页」报给外面
    func testTapNumberStyleToggleOnGridPageSwitchesStyle() throws {
        let p = pad(page: .num)
        var reported: [Bool] = []
        var keys: [KeyPad.Key] = []
        p.persistNumGrid = { reported.append($0) }
        p.onKey = { keys.append($0) }
        p.onTap = { k, _ in keys.append(k) }
        try key(p, "切到九宫格数字").activate?()
        p.layoutIfNeeded()
        XCTAssertTrue(p.grid)
        let toggle = try key(p, "切到单排数字")
        let t = Touch(), tr = try tracker(p), event = UIEvent()
        t.point = CGPoint(x: toggle.frame.midX, y: toggle.frame.midY)
        tr.touchesBegan([t], with: event)
        tr.touchesEnded([t], with: event)
        p.layoutIfNeeded()
        XCTAssertFalse(p.grid, "点了 123 键还在九宫格")
        XCTAssertEqual(reported, [true, false])
        XCTAssertTrue(keys.isEmpty, "切换键不该再作为翻页键上报，实际: \(keys)")
        _ = try key(p, "切到九宫格数字")
    }

    // MARK: 符号表

    func testSymbolsAreOrderedByFrequencyAndDontRepeatWithinARow() {
        func noDup(_ a: [String], _ name: String) {
            XCTAssertEqual(a.count, Set(a).count, "\(name) 里有重复：\(a)")
        }
        for zh in [true, false] {
            noDup(Symbols.commaStrip(zh: zh), "逗号长按条")
            noDup(Symbols.periodStrip(zh: zh), "句号长按条")
            let n = Symbols.numberPage(zh: zh), s = Symbols.symbolPage(zh: zh)
            noDup(n.row + n.punct, "数字页")
            noDup(s.row1 + s.row2 + s.punct, "符号页")
            // 长按条里不放键本身的符号
            XCTAssertFalse(Symbols.commaStrip(zh: zh).contains(zh ? "，" : ","))
            XCTAssertFalse(Symbols.periodStrip(zh: zh).contains(zh ? "。" : "."))
            // 九宫格数字页两侧的键与长按条
            let g = Symbols.gridPage(zh: zh)
            noDup(g.minusStrip, "九宫格减号长按条")
            noDup(g.slashStrip, "九宫格斜杠长按条")
            XCTAssertFalse(g.minusStrip.contains(g.minus))
            XCTAssertFalse(g.slashStrip.contains(g.slash))
            XCTAssertEqual(g.comma, zh ? "，" : ",")
            XCTAssertEqual(g.period, zh ? "。" : ".")
            XCTAssertTrue((Symbols.commaStrip(zh: zh) + Symbols.periodStrip(zh: zh) + n.row + n.punct + s.row1 + s.row2 + s.punct
                           + g.minusStrip + g.slashStrip).allSatisfy { $0.count == 1 }, "只放单个字符，方便按键按标题查找")
        }
        XCTAssertEqual(Symbols.zhComma.first, "、")
        XCTAssertEqual(Symbols.zhPeriod.prefix(3), ["？", "！", "…"])
        XCTAssertEqual(Symbols.enPeriod.prefix(2), ["?", "!"])
        XCTAssertEqual(Symbols.topRowDigits.map(\.1), (1...9).map(String.init) + ["0"])
        // 数字页每行 10 个键，第三行中间 7 个（中文）/ 5 个（英文），两侧是功能键
        XCTAssertEqual(Symbols.zhNumberRow.count, 10)
        XCTAssertEqual(Symbols.enNumberRow.count, 10)
        XCTAssertEqual(Symbols.zhNumberPunct.count, 7)
        XCTAssertEqual(Symbols.enNumberPunct.count, 5)
        XCTAssertEqual(Symbols.zhSymbolRow1.count, 10)
        XCTAssertEqual(Symbols.zhSymbolRow2.count, 10)
        XCTAssertEqual(Symbols.enSymbolRow1.count, 10)
        XCTAssertEqual(Symbols.enSymbolRow2.count, 10)
    }

    // MARK: 长按

    /// 长按「。」弹出符号条，滑到第二格松手输入「！」
    func testLongPressPeriodThenSlideInputsSymbol() throws {
        let p = pad()
        var received: [KeyPad.Key] = []
        p.onKey = { received.append($0) }
        let period = try key(p, "。")
        let t = Touch(), tr = try tracker(p), event = UIEvent()
        t.point = CGPoint(x: period.frame.midX, y: period.frame.midY)
        tr.touchesBegan([t], with: event)
        waitForHold()
        XCTAssertTrue(p.isStripOpen, "长按后没弹出符号条")
        t.point = try XCTUnwrap(p.stripCellCenter(1))
        tr.touchesMoved([t], with: event)
        tr.touchesEnded([t], with: event)
        XCTAssertEqual(received, [.text("！")])
        XCTAssertFalse(p.isStripOpen, "松手后符号条没收起")
        XCTAssertFalse(period.isHighlighted)
    }

    /// 长按后手指不动直接松手：照常输入「。」
    func testLongPressReleaseOnKeyInputsBaseKey() throws {
        let p = pad()
        var received: [String] = []
        p.onKey = { if case .text(let s) = $0 { received.append(s) } }
        let period = try key(p, "。")
        let t = Touch(), tr = try tracker(p), event = UIEvent()
        t.point = CGPoint(x: period.frame.midX, y: period.frame.midY)
        tr.touchesBegan([t], with: event)
        waitForHold()
        XCTAssertTrue(p.isStripOpen)
        tr.touchesEnded([t], with: event)
        XCTAssertEqual(received, ["。"])
    }

    /// 普通点按（没到长按时间）直接输入
    func testTapInputsBaseKeyWithoutStrip() throws {
        let p = pad()
        var received: [String] = []
        p.onKey = { if case .text(let s) = $0 { received.append(s) } }
        p.onTap = { k, _ in if case .text(let s) = k { received.append(s) } }
        let comma = try key(p, "，")
        let t = Touch(), tr = try tracker(p), event = UIEvent()
        t.point = CGPoint(x: comma.frame.midX, y: comma.frame.midY)
        tr.touchesBegan([t], with: event)
        tr.touchesEnded([t], with: event)
        XCTAssertEqual(received, ["，"])
        XCTAssertFalse(p.isStripOpen)
    }

    /// 长按后滑到符号条以外（远高于条）松手：不输入任何东西
    func testLongPressSlideAwayCancels() throws {
        let p = pad()
        var count = 0
        p.onKey = { _ in count += 1 }
        let period = try key(p, "。")
        let t = Touch(), tr = try tracker(p), event = UIEvent()
        t.point = CGPoint(x: period.frame.midX, y: period.frame.midY)
        tr.touchesBegan([t], with: event)
        waitForHold()
        t.point = CGPoint(x: period.frame.midX, y: -80)
        tr.touchesMoved([t], with: event)
        tr.touchesEnded([t], with: event)
        XCTAssertEqual(count, 0)
        XCTAssertFalse(p.isStripOpen)
    }

    /// 首行字母长按出对应数字
    func testTopRowLetterLongPressGivesDigit() throws {
        let p = pad()
        var received: [String] = []
        p.onKey = { if case .text(let s) = $0 { received.append(s) } }
        let w = try key(p, "w")
        let t = Touch(), tr = try tracker(p), event = UIEvent()
        t.point = CGPoint(x: w.frame.midX, y: w.frame.midY)
        tr.touchesBegan([t], with: event)
        waitForHold()
        t.point = try XCTUnwrap(p.stripCellCenter(0))
        tr.touchesMoved([t], with: event)
        tr.touchesEnded([t], with: event)
        XCTAssertEqual(received, ["2"])
    }

    // MARK: 与控制器的衔接

    /// 数字页样式跟着主 App 的设置：设置里选了九宫格，按 123 就直接是九宫格
    func testNumberPageStyleFollowsSetting() throws {
        let defaults = UserDefaults.standard
        let old = defaults.data(forKey: "typing")
        let oldPrefs = Bus.read(TypingPrefs.self, VK.File.typing)
        defer {
            Bus.write(oldPrefs ?? TypingPrefs(), VK.File.typing)
            if let old { defaults.set(old, forKey: "typing") } else { defaults.removeObject(forKey: "typing") }
        }
        var p = TypingPrefs()
        p.numGrid = true
        p.save()
        let pad = ModernPad(frame: CGRect(x: 0, y: 0, width: 390, height: 216))
        pad.set(KeyPad.Spec(page: .num))
        pad.layoutIfNeeded()
        _ = try key(pad, "切到单排数字")
        XCTAssertTrue(pad.grid)
        XCTAssertGreaterThan(try key(pad, "5").frame.width, 60)
    }

    func testSpaceTitleAndReturnKeyFollowState() throws {
        let p = pad()
        let space = try key(p, "空格")
        XCTAssertEqual(space.title(for: .normal), "空格")
        p.update(composing: true)
        XCTAssertEqual(space.title(for: .normal), "首选词")
        p.update(composing: false)
        p.returnKey = KeyPad.ReturnKey(title: "发送", accent: true)
        let enter = try XCTUnwrap(p.keys.first { $0.accessibilityIdentifier == "换行" })
        XCTAssertEqual(enter.title(for: .normal), "发送")
        XCTAssertEqual(enter.style, .enter)
        p.update(composing: true)
        XCTAssertEqual(enter.title(for: .normal), "确认")
    }
}
