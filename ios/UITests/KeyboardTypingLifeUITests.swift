import XCTest

/// 无人值守：在备忘录里用 VoiceKey 键盘打拼音，然后切到后台再回来，重复 3 轮。
/// 验证键盘收起时释放 Rime（leveldb 用户词典）后，扩展不再被 RunningBoard 以 0xDEAD10CC 杀掉。
/// 键盘须已添加并开「允许完全访问」。
final class KeyboardTypingLifeUITests: XCTestCase {
    private let notes = XCUIApplication(bundleIdentifier: "com.apple.mobilenotes")

    override func setUp() { continueAfterFailure = false }

    private var field: XCUIElement { notes.textViews.firstMatch }
    private var mic: XCUIElement { notes.buttons["语音输入"] }

    private func key(_ s: String) -> XCUIElement { notes.buttons[s] }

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
        notes.showVoiceKey(mic)
        XCTAssertTrue(mic.exists, "备忘录里没找到 VoiceKey 键盘")
    }

    func testTypingThenBackground() {
        openNote()
        for i in 1...3 {
            field.tap()
            // 打一串拼音，触发 Rime 用户词典（leveldb）打开
            let before = (field.value as? String) ?? ""
            for c in ["n", "i", "h", "a", "o"] where key(c).exists { key(c).tap() }
            sleep(1)
            let typed = (field.value as? String) ?? ""
            XCTAssertNotEqual(typed, before, "round \(i): 键盘收起再回来后打不出字")
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "round-\(i)-typing"
            shot.lifetime = .keepAlways
            add(shot)
            // 收起键盘 → 切后台
            XCUIDevice.shared.press(.home)
            sleep(3)
            notes.activate()
            XCTAssertTrue(field.waitForExistence(timeout: 6))
        }
    }
}
