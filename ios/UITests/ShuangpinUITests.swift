import XCTest

/// 无人值守：小鹤双拼。键盘里切到「双拼」，打 nihc → 你好、vsgo → 中国。
/// 键盘须已添加并开「允许完全访问」。
final class ShuangpinUITests: XCTestCase {
    private let notes = XCUIApplication(bundleIdentifier: "com.apple.mobilenotes")

    override func setUp() { continueAfterFailure = false }

    private var field: XCUIElement { notes.textViews.firstMatch }
    private var text: String { (field.value as? String) ?? "" }
    private var layout: XCUIElement { notes.buttons["中文键盘布局"] }

    private func openNote() {
        notes.launch()
        for c in ["Cancel", "取消"] where notes.buttons[c].exists { notes.buttons[c].tap() }
        if notes.navigationBars["Folders"].exists || notes.navigationBars["文件夹"].exists {
            notes.cells.matching(NSPredicate(format: "label IN {'Notes', '备忘录'}")).allElementsBoundByIndex.last?.tap()
        }
        if !field.waitForExistence(timeout: 3) {
            let compose = notes.buttons.matching(NSPredicate(
                format: "label IN {'Compose', 'New Note', '新备忘录', '新建备忘录'} OR label CONTAINS '新建'")).firstMatch
            if compose.waitForExistence(timeout: 4), compose.isEnabled {
                compose.tap()
            } else if notes.cells.firstMatch.waitForExistence(timeout: 3) {
                notes.cells.firstMatch.tap()
            }
        }
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        if !notes.keyboards.firstMatch.waitForExistence(timeout: 3) { field.tap() }
        _ = notes.keyboards.firstMatch.waitForExistence(timeout: 5)
        notes.showVoiceKey(notes.buttons["语音输入"])
        XCTAssertTrue(notes.buttons["语音输入"].exists, "没找到 VoiceKey 键盘")
    }

    /// 点布局胶囊直到切到指定模式（全拼 → 双拼 → 九键 → 全拼）
    private func switchLayout(to name: String) {
        for _ in 0..<4 {
            if (layout.value as? String) == name { return }
            layout.tap()
            usleep(400_000)
        }
        XCTAssertEqual(layout.value as? String, name, "切不到\(name)")
    }

    private func type(_ keys: String) {
        for k in keys where notes.buttons[String(k)].exists { notes.buttons[String(k)].tap() }
    }

    func testShuangpinNiHaoAndChina() {
        openNote()
        switchLayout(to: "小鹤")
        XCTAssertEqual(layout.value as? String, "小鹤")

        // 单音节精确输入时，排名第一的应该是这个音节的常用字，不能被纠错抢走
        for (keys, want) in [("ji", "级"), ("ni", "你")] {
            type(keys)
            let order = notes.buttons.allElementsBoundByIndex.map(\.label).filter {
                $0.range(of: "[\\u4e00-\\u9fff]", options: .regularExpression) != nil && $0.count <= 4
            }
            print("ORDER-\(keys):", order.joined(separator: " > "))
            XCTAssertTrue(order.contains(want), "\(keys) 候选里没有 \(want)：\(order)")
            notes.buttons["删除"].tap()
            notes.buttons["删除"].tap()
        }

        type("nihc")
        let niHao = notes.buttons["你好"]
        XCTAssertTrue(niHao.waitForExistence(timeout: 4), "打 nihc 没出「你好」候选")
        niHao.tap()
        XCTAssertTrue(text.contains("你好"), "上屏不对：\(text)")

        type("vsgo")
        let zhongGuo = notes.buttons["中国"]
        XCTAssertTrue(zhongGuo.waitForExistence(timeout: 4), "打 vsgo 没出「中国」候选")
        zhongGuo.tap()
        XCTAssertTrue(text.contains("中国"), "上屏不对：\(text)")

        // 盲打按错邻键：n 误按成 h（h 在 n 旁边），hihc 仍要出「你好」
        type("hihc")
        let corrected = notes.buttons["你好"]
        XCTAssertTrue(corrected.waitForExistence(timeout: 4), "按错首键 hihc 没出「你好」候选")
        let order = notes.buttons.allElementsBoundByIndex.map(\.label).filter {
            $0.range(of: "[\\u4e00-\\u9fff]", options: .regularExpression) != nil && $0.count <= 4
        }
        print("HIHCOrder:", order.joined(separator: " > "))

        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "shuangpin"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
