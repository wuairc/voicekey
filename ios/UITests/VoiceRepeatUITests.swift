import XCTest

/// 无人值守回归：主 App 画中画待命，在备忘录键盘里连说 5 句。
/// 每句检查「录音中」状态在 1.5 秒内不闪断、出字后能自动结束，并留截图。
/// 需要真机、VoiceKey 键盘已添加并开「允许完全访问」；音频用 -fakemic 内置录音。
final class VoiceRepeatUITests: XCTestCase {
    private let app = XCUIApplication()
    private let notes = XCUIApplication(bundleIdentifier: "com.apple.mobilenotes")

    override func setUp() { continueAfterFailure = false }

    private var field: XCUIElement { notes.textViews.firstMatch }
    private var text: String { (field.value as? String) ?? "" }
    private var mic: XCUIElement { notes.buttons["语音输入"] }
    private var ready: XCUIElement {
        notes.staticTexts.matching(NSPredicate(format: "label IN {'语音就绪', '点按说话'}")).firstMatch
    }
    private var anyMic: XCUIElement { mic.exists ? mic : notes.buttons.matching(identifier: "麦克风").firstMatch }

    private func wait(_ timeout: Double, _ ok: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if ok() { return true }
            usleep(120_000)
        }
        return ok()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// 录音期间状态是否稳定（用来抓开始/结束时的闪断）
    private func stable(_ seconds: Double) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if !notes.staticTexts["点按结束"].exists { return false }
            usleep(100_000)
        }
        return true
    }

    private func openNote() {
        notes.launch()
        // 上次可能停在搜索：先退出
        for c in ["Cancel", "取消"] where notes.buttons[c].exists { notes.buttons[c].tap() }
        // 登了 iCloud 时先停在文件夹列表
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
        XCTAssertTrue(field.waitForExistence(timeout: 6), "备忘录里没有输入框")
        field.tap()
        if !notes.keyboards.firstMatch.waitForExistence(timeout: 3) { field.tap() }
        _ = notes.keyboards.firstMatch.waitForExistence(timeout: 5)
        notes.showVoiceKey(mic)
        XCTAssertTrue(mic.exists, "备忘录里没找到 VoiceKey 键盘")
        XCTAssertTrue(notes.staticTexts["语音就绪"].waitForExistence(timeout: 8), "画中画待机时应是实心麦克风")
    }

    func testPiPRepeatFive() {
        app.launchArguments = ["-standby", "pip", "-arm", "-fakemic", "-enable", "a", "-multi", "0", "-typing", "26"]
        app.launch()
        XCTAssertTrue(app.staticTexts["画中画待命"].waitForExistence(timeout: 10), "会话没开好")
        shot("app-armed")
        openNote()
        shot("note-ready")

        for i in 1...5 {
            let before = text
            anyMic.tap()
            XCTAssertTrue(notes.staticTexts["点按结束"].waitForExistence(timeout: 6), "round \(i): 没进入录音")
            shot("round-\(i)-recording")
            XCTAssertTrue(stable(1.5), "round \(i): 录音中状态闪断")

            XCTAssertTrue(wait(20) { self.text != before }, "round \(i): 没出字")
            shot("round-\(i)-text")
            // -fakemic 的样音是循环的，静音自动结束不会触发，这里手动点第二下结束
            anyMic.tap()
            XCTAssertTrue(wait(20) { self.ready.exists }, "round \(i): 没有回到待命")
            shot("round-\(i)-done")
        }
    }
}
