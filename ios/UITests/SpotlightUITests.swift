import XCTest

/// 诊断：打开桌面下拉的 Spotlight 搜索框，让 VoiceKey 键盘出现，配合 idevicesyslog 看 keyboardType 等特征。
final class SpotlightUITests: XCTestCase {
    private let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func testSpotlightTraits() {
        sb.activate()
        sleep(1)
        let start = sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let end = sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)
        let field = sb.searchFields.firstMatch
        if field.waitForExistence(timeout: 4) {
            field.tap()
        } else {
            sb.staticTexts["Search"].tap()
        }
        _ = sb.keyboards.firstMatch.waitForExistence(timeout: 3)
        print("KBCOUNT:", sb.keyboards.count, "MIC:", sb.buttons["语音输入"].exists)
        var keys = Set<String>()
        for b in sb.buttons.allElementsBoundByIndex { keys.insert(b.label) }
        print("KBKEYS:", keys.sorted().prefix(40).joined(separator: " | "))
        sleep(3)
        var labels = Set<String>()
        for t in sb.staticTexts.allElementsBoundByIndex { labels.insert(t.label) }
        print("SPOTLIGHT:", labels.sorted().prefix(20).joined(separator: " | "))
        sleep(2)
    }
}
