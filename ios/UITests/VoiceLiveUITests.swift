import XCTest

/// 无人值守：主 App 已经在后台待命（不由测试启动），验证键盘能读到会话并直接开始录音。
/// 复现「点麦克风跳 App、不回来」：如果键盘拿不到状态，点麦克风会拉起主 App 而不是开录。
/// 跑之前先手动启动主 App 并让它进入画中画待命（可用 `-arm` 启动参数）。
final class VoiceLiveUITests: XCTestCase {
    private let notes = XCUIApplication(bundleIdentifier: "com.apple.mobilenotes")

    override func setUp() { continueAfterFailure = false }

    private var field: XCUIElement { notes.textViews.firstMatch }
    private var text: String { (field.value as? String) ?? "" }
    private var mic: XCUIElement { notes.buttons["语音输入"] }
    private var anyMic: XCUIElement { mic.exists ? mic : notes.buttons.matching(identifier: "麦克风").firstMatch }
    private var ready: XCUIElement {
        notes.staticTexts.matching(NSPredicate(format: "label IN {'语音就绪', '点按说话'}")).firstMatch
    }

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

    func testKeyboardSeesRunningApp() {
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
        shot("keyboard")
        // 关键断言：已经在后台跑着的主 App 必须被键盘看到
        XCTAssertTrue(notes.staticTexts["语音就绪"].waitForExistence(timeout: 8),
                      "键盘没读到会话状态：点麦克风会拉起主 App")
        let before = text
        anyMic.tap()
        XCTAssertTrue(notes.staticTexts["点按结束"].waitForExistence(timeout: 6), "点麦克风没有直接开始录音")
        XCTAssertTrue(wait(20) { self.text != before }, "没有出字")
        shot("recording")
        anyMic.tap()
        XCTAssertTrue(wait(20) { self.ready.exists }, "没有回到待命")
        shot("done")
    }
}
