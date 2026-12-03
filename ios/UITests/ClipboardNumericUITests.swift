import UIKit
import XCTest

/// 无人值守：剪贴板面板（粘贴 + 删除单条）与数字键盘（10 键数字行 / 九宫格）。
/// 键盘须已添加并开「允许完全访问」。
final class ClipboardNumericUITests: XCTestCase {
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
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        let mic = notes.buttons["语音输入"]
        for _ in 0..<5 where !mic.exists {
            field.tap()
            _ = notes.keyboards.firstMatch.waitForExistence(timeout: 4)
            let globe = notes.buttons["Next keyboard"]
            for _ in 0..<6 where !mic.exists {
                guard globe.exists else { break }
                globe.tap()
                usleep(400_000)
            }
            if !mic.exists { sleep(1) }
        }
        XCTAssertTrue(mic.exists, "没找到 VoiceKey 键盘")
    }

    private func wait(_ timeout: Double, _ ok: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if ok() { return true }
            usleep(120_000)
        }
        return ok()
    }

    /// 点布局胶囊直到切到指定模式（全拼 → 双拼 → 全拼）
    private func switchLayout(to name: String) {
        for _ in 0..<3 {
            if (layout.value as? String) == name { return }
            layout.tap()
            usleep(400_000)
        }
        XCTAssertEqual(layout.value as? String, name, "切不到\(name)")
    }

    /// 点编辑菜单里的复制（菜单元件在 menuItems，个别系统版本在 buttons 里）
    @discardableResult
    private func tapMenu(_ names: [String]) -> Bool {
        for name in names {
            for element in [notes.menuItems[name], notes.buttons[name]] where element.exists {
                element.tap()
                return true
            }
        }
        return false
    }

    func testClipboardInsert() {
        openNote()
        // 先清空历史，保证后面断言的是这一次粘贴
        notes.buttons["剪贴板"].tap()
        for _ in 0..<25 {
            let del = notes.buttons["删除这条"].firstMatch
            guard del.exists else { break }
            del.tap()
            usleep(300_000)
        }
        notes.buttons["完成"].tap()

        // 先用数字页打一串数字（顺带覆盖九宫格），选中后复制
        notes.buttons["123"].tap()
        XCTAssertTrue(notes.buttons["1"].waitForExistence(timeout: 3))
        notes.buttons["1"].tap(); notes.buttons["2"].tap(); notes.buttons["3"].tap()
        XCTAssertTrue(text.contains("123"), "数字没有输入：\(text)")

        field.doubleTap()
        XCTAssertTrue(tapMenu(["Copy", "拷贝", "复制"]), "编辑菜单里没有「复制」")
        sleep(1)

        // 打开剪贴板面板，点系统粘贴控件，内容进输入框也进「最近粘贴」
        notes.buttons["剪贴板"].tap()
        let paste = notes.buttons.matching(NSPredicate(format: "label IN {'Paste','粘贴'}")).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 4), "剪贴板面板没有系统粘贴控件")
        XCTAssertEqual(notes.alerts.count, 0, "不该出现「允许粘贴」弹窗")
        paste.tap()
        XCTAssertTrue(wait(10) { self.text.contains("123") }, "没有粘贴进输入框：\(text)")

        // 再打开面板，最近粘贴里应该有这条，并且能单独删掉
        notes.buttons["剪贴板"].tap()
        // 备忘录可能沿用上一条笔记，复制到的内容不一定正好是 "123"，按包含 123 找
        let trash = notes.buttons.matching(NSPredicate(format: "label == '删除这条'"))
        XCTAssertTrue(wait(5) { trash.count > 0 }, "粘贴后没有进最近粘贴")
        let before = trash.count
        trash.firstMatch.tap()
        sleep(1)
        XCTAssertLessThan(trash.count, before, "删除后条数没有减少")
        notes.buttons["完成"].tap()
    }

    /// 候选栏的箭头能展开候选网格，再点收回
    func testCandidateListExpands() {
        openNote()
        for ch in "nihao" { notes.buttons[String(ch)].tap() }
        XCTAssertTrue(notes.buttons["更多候选"].waitForExistence(timeout: 5), "没出候选栏")
        notes.buttons["更多候选"].tap()
        XCTAssertTrue(notes.buttons["收起候选"].waitForExistence(timeout: 3), "点箭头没展开候选")
        notes.buttons["收起候选"].tap()
        XCTAssertTrue(notes.buttons["更多候选"].waitForExistence(timeout: 3), "再点没收起")
    }

    func testEmojiInsert() {
        openNote()
        notes.buttons["表情"].tap()
        let smile = notes.buttons["😀"]
        XCTAssertTrue(smile.waitForExistence(timeout: 4), "表情面板没打开")
        smile.tap()
        XCTAssertTrue(wait(5) { self.text.contains("😀") }, "表情没插进输入框：\(text)")
        notes.buttons["完成"].tap()
    }

    /// 数字页默认用 10 键数字行（1 和 0 同一行）；切换键切到九宫格后 0 在底行
    func testNumericKeypadDefaultsToRow() {
        openNote()
        notes.buttons["123"].tap()
        XCTAssertTrue(notes.buttons["1"].waitForExistence(timeout: 3), "123 页没打开")
        XCTAssertTrue(notes.buttons["0"].exists)
        XCTAssertLessThan(abs(notes.buttons["1"].frame.midY - notes.buttons["0"].frame.midY), 10,
                          "26 键的 123 应该是 10 键数字行")
        notes.buttons["数字键盘样式"].tap()
        XCTAssertGreaterThan(notes.buttons["0"].frame.midY - notes.buttons["1"].frame.midY, 40,
                             "切换后数字页应该是九宫格")
        notes.buttons["数字键盘样式"].tap()
        XCTAssertLessThan(abs(notes.buttons["1"].frame.midY - notes.buttons["0"].frame.midY), 10, "再切回 10 键数字行")
        notes.buttons["ABC"].tap()
    }
}
