import Foundation
import Pinyin

// 用法：Repro disappear（复现 viewWillDisappear 完整顺序） / Repro control（不做后续 composer 访问）
let mode = CommandLine.arguments.dropFirst().first ?? "disappear"
let composer = Composer()

// ---- 键盘出现：viewWillAppear 里 warm()，用户按下第一个拼音字母 ----
PinyinLoader.warm(composer.layout)
_ = composer.type(Character("n"))          // Composer.use() 把 sessionLoaded 置 true
let baseline = PinyinEngine.probe.starts
print("baseline: start=\(baseline) shutdown=\(PinyinEngine.probe.shutdowns)")

// ---- 逐行对应 KeyboardViewController.viewWillDisappear(:) 201-207 ----
composer.clear()                            // :202  先清组字（会用会话，但不会重置 sessionLoaded）
PinyinLoader.suspend()                      // :203  queue.async { sessions.removeAll(); engine = nil; shutdown() }
// reset()                                  // :204  只读写语音状态，不触碰 composer
if mode == "disappear" {
    _ = composer.isComposing                // :205  syncMarked() -> :1366  `composer.isComposing`
    // expanded = false                    // :206
    _ = composer.pinyinOptions              // :207  closeSheet() -> render() -> renderTyping() :1262
    // endCursorMode / endBackTouch / finishClear 同理走 render
} else {
    _ = PinyinEngine.probe.waitForShutdown(1)
}

let after = PinyinEngine.probe.starts
print("after:    start=\(after) shutdown=\(PinyinEngine.probe.shutdowns)")
print("trace:    \(PinyinEngine.probe.trace.joined(separator: " -> "))")

if mode == "disappear" {
    let reproduced = after == baseline + 1
    print(reproduced
          ? "RESULT: REPRODUCED — 收起键盘期间又调用了一次 PinyinEngine.start()（leveldb 重新打开）"
          : "RESULT: NOT REPRODUCED — 该路径已不再重建引擎")
    exit(reproduced ? 0 : 1)
} else {
    let ok = after == baseline
    print(ok
          ? "RESULT: CONTROL OK — 没有后续 composer 访问时不会重建"
          : "RESULT: CONTROL FAILED")
    exit(ok ? 0 : 2)
}
