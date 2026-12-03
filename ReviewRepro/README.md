# 争议点复现用例（voicekey，2026-11-12）

针对第二轮 review 后仍有分歧的命题，给出**可重复执行**的判定用例。全部只读取/复制现有源码，不改动任何生产代码；新增文件只在本目录。

## 运行

```bash
cd /Users/ty/code/tool/voicekey

# TC-1 收起键盘是否重新初始化 Rime（编译真实 Typing.swift）
ReviewRepro/SuspendReinit/run.sh

# TC-3 / TC-4 钥匙串「失败即删 / 超限即删」的零并发后果
ReviewRepro/KeychainDelete/run.sh

# TC-2 / TC-5 / TC-7 / TC-8 / TC-9 / TC-10 源码判定
python3 ReviewRepro/static_checks.py
```

三个脚本都带**漂移保护**：每次运行先校验真实源码里的关键行/调用顺序仍然成立，源码一变就报错要求重写用例，不会拿旧结论糊弄。

## 判定汇总（本机已跑）

| ID | 争议命题（对方说法） | 用例类型 | 结果 |
|---|---|---|---|
| TC-1 | 「先 `composer.clear()` 再 `suspend()` 已经修好，不会再初始化 Rime」 | 编译真实源码 + 桩，确定性 | **反例成立**：`start#1 → shutdown#1 → start#2`，日志出现两次 `pinyin init` |
| TC-2 | 「0.5s 轮询会纠正 `alive`」 | 源码判定 + 真机计时用例 | **不成立**：轮询只写 `alive = true`，唯一的 `= false` 在 ping 超时回调 |
| TC-3 | 「彻底修要加 seq 信封，所以不改」 | 零并发确定性反例 + 反事实 | **不成立**：删掉 `kcDelete` 一行即可保住副本，不需要 seq |
| TC-4 | 「只有 >8KB 的历史走命名剪贴板，≤8KB 在钥匙串里重启还在」 | 确定性数据构造 | **不成立**：整份数组一超 8192B，`kcDelete` 把**全部**条目的钥匙串副本删掉 |
| TC-5 | 「删掉两条日志就消除了主线程 IO」 | 调用图判定 | **不成立**：一条命令最多 3 次通知 / 3 次 `drain`，每次都同步 `Bus.read`（Darwin 通知可能被合并） |
| TC-6 | 「PiP 闲置 Setup 失败是 `-onboarded NO` 引导流程的既有问题」 | 源码判定 + 真机用例 | **不成立**：`Launch.has` 忽略值，`-onboarded NO` 恰恰是**跳过引导** |
| TC-7 | 「PROTOCOL.md 已更新 / Bus.root 已修」 | 源码判定 | **只修了一部分**：传输段、调试段、`dir`/`logURL` 均未同步 |
| TC-8 | 「新文件拆 PR 时提交就行，不是缺陷」 | clean-clone 清单判定 | 接受定性；14/14 个构建硬依赖仍未纳管，给出可复现的构建失败路径 |
| TC-9 | （未回应）`engine.correction` 数据竞争 | 源码判定 + TSAN 用例 | **仍在**：后台写 / 主线程读，无同步，32 个单测覆盖不到 |
| TC-10 | 「`-pipidlesec` 已接上」 | 真机用例 | 未验证；给出带日志判定的最小验证路径 |

---

## TC-1 收起键盘后是否重新初始化 Rime ★ 最关键

**争议**：对方把 `viewWillDisappear` 里的顺序改成 `composer.clear()` → `PinyinLoader.suspend()`，认为已解决重新打开 leveldb 的问题；我上一轮指出 `:205 syncMarked()` / `:207 closeSheet()` 仍会访问 `composer`。

**为什么可确定性复现**：`PinyinLoader.suspend()` 往串行 `queue` 投一个 async 块；随后任何 `composer.isComposing` 都走 `live → session() → queue.sync { make() }`。FIFO 保证 suspend 块一定先跑完（`engine = nil` + `shutdown()`），`make()` 必然看到 `engine == nil` 而重新 `PinyinEngine.start()`。`Composer.clear()` 不重置 `sessionLoaded`（只有 `layout.willSet` 且值变化才重置），所以「打过字后收起键盘」必然命中。

**用例**：`ReviewRepro/SuspendReinit/run.sh` 每次把仓库里真实的 `ios/Keyboard/Typing.swift` 复制进 SwiftPM 工程，只把 `Pinyin` / `UIKit` / `Bus` 换成可观测桩；`main.swift` 按 `KeyboardViewController.swift:201-207` 逐行还原调用顺序。两个分支：

- `control`：收起后不再访问 composer → 断言 `engine.start` 次数不变。
- `disappear`：补上 `:205 syncMarked()` 的 `composer.isComposing` 和 `:207 renderTyping()` 的 `composer.pinyinOptions` → 断言 `+1`。

**实测输出**：

```
=== CONTROL ===
[bus] pinyin init 3ms
baseline: start=1 shutdown=0     after: start=1 shutdown=1     trace: start#1 -> shutdown#1
=== DISAPPEAR ===
[bus] pinyin init 1ms
baseline: start=1 shutdown=0
[bus] pinyin init 0ms
after:    start=2 shutdown=1     trace: start#1 -> shutdown#1 -> start#2
RESULT: REPRODUCED — 收起键盘期间又调用了一次 PinyinEngine.start()（leveldb 重新打开）
```

**真机对应信号**：`Typing.swift:52` 的 `Bus.log("pinyin init Nms")` 在一次「打开键盘 → 打字 → 收起」里出现**两次**（键盘侧走 `os_log`，`idevicesyslog` / Console 抓 `subsystem=com.panic42.voicekey category=bus`）。附带的 `TypingStats.summary` 里 `load=` 也会累加一次（`-typing 26,metrics` 打开键盘底部耗时显示）。

**修法方向（供判定用，非本轮要求）**：给 `Composer` 加 `invalidate()` 同时置 `sessionLoaded = false` 并丢弃会话引用；或把 `suspend()` 移到所有可能访问 `live` 的调用之后；并保证后台 `finalize()` 期间没有在飞会话操作。

---

## TC-2 「0.5s 轮询会纠正 alive」

**判定**（`static_checks.py` TC-2 / TC-2b，已 CONFIRMED）：

- `pollState()` 内唯一的 alive 赋值是 `self.alive = true`（:295）；`received()` 是 `alive = true`（:267）。
- 全文件 `alive = false` 只有两处：声明处 :94 和 `sendPing` 超时回调 :313。
- `received()` 里 `alive = true`、`lastHeard = now` 都在 `if let s = LiveState.load()` 之外，读不到状态也刷新心跳，把 `tick()` 的 probe 从 1.5s 推到 5s。

**判别性真机用例**（贴进 `ios/UITests/PipStandbyUITests.swift`，复用其 `standby()` / `wait()` / `ready`）：

```swift
/// 区分「轮询纠正」与「ping 超时纠正」：前者应在 2s 内生效，后者要等 5s probe + 0.5s 超时
func testAliveCorrectionComesFromPingNotPolling() {
    standby(["-idlesec", "0"])                       // 关掉常开麦闲置干扰
    XCTAssertTrue(notes.staticTexts["语音就绪"].waitForExistence(timeout: 5))
    app.terminate()                                  // 主 App 不再发状态、不再发通知
    let t0 = Date()

    // 0.5s 轮询跑了 4 轮；若「轮询会纠正」成立，此处应变空心
    XCTAssertTrue(notes.staticTexts["语音就绪"].waitForExistence(timeout: 2.2),
                  "2.2s 内仍实心 → 轮询没有纠正 alive")
    print("t+2.2s 仍实心, elapsed=\(Date().timeIntervalSince(t0))")

    // 5s probe + 0.5s 超时后应空心：纠正其实来自 ping
    XCTAssertTrue(wait(8) { notes.staticTexts["点麦克风说话"].exists },
                  "8s 后应变空心（alive=false 只可能来自 sendPing 超时回调）")
}
```

补充边界：`tick():334` 的 probe 有 `utt == nil && mySeq == 0` 前置条件。句子发出后（`mySeq > 0`）主 App 被杀，probe 永不发出，`alive` 会一直保持 true，顶板仍是实心麦克风——这才是该设计的实际风险，可用 `standby()` 后 `anyMic.tap()` 起一句再 `app.terminate()`、等 12s 断言仍为「语音就绪」来复现。

---

## TC-3 / TC-4 钥匙串「写失败即删」与剪贴板历史丢失

**用例**：`ReviewRepro/KeychainDelete/run.sh`。把 `Bus.swift:109-124 / 156-179 / 185-191 / 201-223` 的分支结构逐行照抄成可注入版本（只把 `SecItem*` / `UIPasteboard` 换成字典），`run.sh` 每次校验真实源码的 8 个关键行仍在。

**S1（零并发、零失败注入，推翻 TC-4）**：先写 3 条短文本（JSON 88B，钥匙串有副本），再加入 1 条 3000 汉字文本（整份 JSON 9107B > 8192）→ `:117 kcDelete("clipboard.json")` 把**整份文件**的钥匙串副本删掉；模拟设备重启后 `busRead` 返回 nil，3 条短文本一起丢。反事实：只去掉这一行 `kcDelete`，重启后历史仍在。

> 关键点是 `clipboard.json` 是**一个 JSON 数组**，不是按条目分开存。`KeyboardViewController.swift:732` 允许单条 5000 字、`:666/:737` 保留 20 条；只要数组总量越过 8192B（一条约 2700 汉字就够），`Bus.write` 就走超限分支删掉整份钥匙串副本。而 `persistedFiles` 不含 `clipboard.json`、写入方是 `appex`（`persist` 被拦截），因此它只活在命名剪贴板 + 进程内存里。

**S2（零并发，推翻 TC-3）**：完全串行，注入一次 `kcWrite` 返回 false（`errSecInteractionNotAllowed` 或并发 `errSecDuplicateItem`），`:114` 的 `if !kcWrite { kcDelete }` 立即删掉已有的有效 `config.json` 副本。反事实：只在超限分支删、其余写失败保留旧值，副本完好。

**实测**：`ALL CHECKS PASSED — 两条争议命题均被确定性反例推翻`。

**诚实边界**：去掉 `kcDelete` 后保留的是**旧值**，对 `state.json` 会出现「读到旧状态」；彻底解决新鲜度确实需要序号/时间戳或调整 `blob()` 优先级。但「不能只靠一行止血」和「必须上 seq 信封」是两回事，S1/S2 只反证后者与「只有毫秒级并发才出现」这两个具体命题。

---

## TC-5 一条命令的主线程同步 IO

`static_checks.py` TC-5 / TC-5b 判定（`CommandQueue.send` 与 `Session.drain`）：

| 位置 | 次数 | 动作 |
|---|---|---|
| `CommandQueue.send` :541-543 | 2 | `Bus.read(cmd)` + `Bus.read(state)`，无 App Group 时都是同步钥匙串 IPC |
| `CommandQueue.send` :546 | 1 | `Bus.write(cmd)` |
| `CommandQueue.send` :549-552 | 3 | `Bus.post(Note.cmd)`：1 次立即 + 0.15s / 0.45s 各补一次 |
| `Session.drain()` :428 | 最多 3 | 每次通知都先 `Bus.read(cmd)`，**在** `guard !cmds.isEmpty` **之前**；后两次即使 `cmds` 为空也各做一次同步读（Darwin 通知合并时少于 3 次） |

**我方更正**：上一轮我说「每次通知都同步 `Bus.log("cmd #…")`」不够准确——`Bus.log` 在 `for` 循环里，每条命令只写一次文件；重复通知带来的额外开销是 **2 次同步 `Bus.read`**，不是 2 次日志写。结论（删掉的两条只是计时日志，主线程 IO 未消除）不变。

**可量化的真机用例**：`-typing 26,metrics` 打开键盘耗时显示，连点 20 次任意字母键，读取 `p95` / `max`；与把 `:550/:552` 两行补发注释掉的同环境对照。若补发确实是主线程同步 IPC，p95 应有可测差异。更精确的做法是给 `Bus.read` 加 `os_signpost` 后在 Instruments 里数一次 `endSession` 触发的 `SecItemCopyMatching` 次数（预期 ≥ 4：send 2 次 + 3 次 drain 中的 1 次有效 + 后续 publish 相关）。

---

## TC-6 PiP 闲置超时：Setup 失败归因与最小验证路径

**TC-10 判定（已 CONFIRMED）**：`Launch.has` 实现是 `ProcessInfo.processInfo.arguments.contains(flag)`，**只看 flag 是否存在、忽略后面的值**；`VoiceKeyApp.swift:12` 只要带 `-onboarded` 就 `UserDefaults.standard.set(true, forKey: "onboarded")`，即**跳过引导**（`PROTOCOL.md` 调试段也这么写）。`PipStandbyUITests.standby()` 传的 `["-onboarded", "NO", …]` 里 `"NO"` 只是个被忽略的占位值，引导页根本不会显示。所以「Setup 失败是 `-onboarded NO` 引导流程在当前设备状态下走不通」这个归因与代码相反。

**判别方法**：`VoiceKeyApp.init()` 第一行就 `Bus.log("launch args=… group=…")`，启动参数是否真的传到主 App 可以直接判定，无需猜：

```bash
# 1) 只跑这一个用例
xcodebuild test -project ios/VoiceKeyIOS.xcodeproj -scheme VoiceKeyUITests \
  -destination 'id=<UDID>' -allowProvisioningUpdates \
  -only-testing:PipStandbyUITests/testPipIdleTimeoutEndsSession

# 2) 拉主 App 的 log.txt（路径见 Bus.logURL，无 App Group 时在 App 容器 Library/Caches）
#    用 devicectl / idevice 工具取出后：
grep 'launch args=' log.txt | tail -1
# 期望包含 "-pipidlesec" "20"；若这一行都没有 → App 没带参数起来，是 Setup/安装问题
# 若有这一行但 pip 未在 20s 消失 → -pipidlesec 未生效或 Idle.expiry 分支有问题
```

**补两个当前缺失的断言**（贴进 `PipStandbyUITests.swift`，替换/补充 `testPipIdleTimeoutEndsSession`）：

```swift
func testPipIdleTimeoutEndsSessionWithReminderAndRenew() {
    standby(["-pipidlesec", "20"])
    XCTAssertNotNil(pip)

    // PROTOCOL.md:132 承诺「expiresAt - now < 30 时键盘提醒」；20s 的用例全程处于这个区间
    XCTAssertTrue(notes.staticTexts.matching(
        NSPredicate(format: "label CONTAINS '自动续期'")).firstMatch.waitForExistence(timeout: 8),
        "到期前 30s 应有键盘提醒，当前零覆盖")

    // 说话自动续期：tap 一次麦克风触发 touch/start，20s 后小窗不应消失
    anyMic.tap()
    sleep(3)
    XCTAssertTrue(wait(25) { self.pip != nil }, "说话后应自动续期，不应在 20s 到期结束")

    // 再静置到新的一次到期
    XCTAssertTrue(wait(60) { self.pip == nil }, "续期后重新计时，到点应自动结束")
}
```

> 现有 `testPipIdleTimeoutEndsSession` 只断言「小窗消失」。`PROTOCOL.md:132` 新写的「到期前 30 秒键盘提醒」「说话自动续期」、`endReason: idle` / `active=false` 都没有断言，而默认 30 分钟会改变**所有升级用户**的行为。这个用例跑通之前不宜结案。

---

## TC-7 / TC-8 文档与构建清单

`static_checks.py` TC-7 / TC-7b / TC-7c / TC-8 判定（已 CONFIRMED）：

- `PROTOCOL.md:5` 仍写「双方只靠 App Group `group.do.j3.voicekey` 通信」、`:9` 仍写「内容：App Group 下 *.json」，与 `Bus.swift:101-124 / 201-223` 的剪贴板+钥匙串实现直接矛盾。
- 调试段仍写「`PipStandbyUITests` 覆盖…超过原闲置时长仍待命且无倒计时」，启动参数段只有 `-idlesec` 没有 `-pipidlesec`；`PipStandbyUITests.swift:209` 旧注释仍压在新用例上方。只改了 :132 一段 ≠ 文档已同步。
- `root` 现在校验 `createDirectory`，但 `dir`(:58) 和 `logURL`(:261) 仍直接用未校验的 `containerURL`；恰好在「返回路径但不可写」这一修复针对的场景下日志静默失败。
- 14/14 个构建硬依赖未纳管（1 个 patch、7 个 schema、6 个 UITests）。**可复现的构建失败**：`git clean -fdx` 的全新 clone 里跑 `ios/Pinyin/build-data.sh` / `build-xcframework.sh`，`set -e` 会因 `patches/rime-adjacency-correction.patch` 与 prism/schema 缺失直接退出。定性上接受「拆 PR 时提交即可」，这里只要求把它变成清单检查而不是口头约定。

---

## TC-9 `engine.correction` 数据竞争（未被回应）

`static_checks.py` TC-9 判定（已 CONFIRMED）：`Typing.swift:18-24` 的 `setCorrection` 在 `queue.async` 里写 `engine?.correction = on`，`PinyinSession.swift:268` 的 `mergeFixes()` 在主线程读 `guard engine.correction`；`PinyinEngine.correction` 是普通 `var`，无锁、无 actor 隔离。另 `PinyinEngine.shutdown()` 在后台 finalize，主线程可能仍持有 `PinyinSession` 并正在 `confirmAll()` 循环里调用 C API。

**建议用例**（现有 32 个测试全在 `ios/Pinyin` 包内单线程运行，覆盖不到）：

```swift
// 在 PinyinTests.swift 加；用 `swift test --disable-sandbox -Xswiftc -sanitize=thread` 跑
func testCorrectionToggleUnderTyping() {
    let e = try! PinyinEngine.start(userDirectory: PinyinEngine.defaultUserDirectory)
    let s = PinyinSession(engine: e, layout: .qwerty)
    DispatchQueue.concurrentPerform(iterations: 2) { i in
        if i == 0 {
            for _ in 0..<2000 { e.correction.toggle() }                    // 模拟 setCorrection 的后台写
        } else {
            for _ in 0..<2000 { s.type("n"); _ = s.candidates; s.clear() } // 模拟主线程输入
        }
    }
}
```

注意：直接 `swift test` 在本机因 `sandbox-exec` 失败，必须用 `--disable-sandbox`（对方报的 32/32 用这条命令我复现过，属实）。这 32 个用例只覆盖 `Pinyin` 包里的引擎与纠错，12 项修复里只有 `mergeFixes` gate 与 `defer` 两项被自动化覆盖。

---

## 这些用例不能证明什么

- TC-1 证明的是**调用序列必然触发二次 `PinyinEngine.start()`**，不是证明真机一定被 0xDEAD10CC 杀掉；是否触发 jetsam 取决于系统挂起时机。
- TC-3/S2 的写失败是注入的，不证明该失败在真机上的**发生频率**；反例针对的是「需要毫秒级并发」和「必须 seq 信封」这两个具体断言。
- TC-2 / TC-5 / TC-7 / TC-9 / TC-10 是源码判定，给出的是确定性事实；真机侧的行为仍以 TC-2、TC-6 的 XCTest 为准。
- 「UIPasteboard 后台线程访问」「Bus 不进 PR」「签名/bundle 迁移」属于风险判断与流程约定，无法用单元测试裁决，本轮不列为待判项。

---

# 第三轮：修复后复评（2026-11-12 23:45）

`static_checks.py` 已升级为 **v2**（13 条判定，13/13 与当前源码一致）；v1 的 10 条里 4 条因修复失效，其中 **TC-9 是 v1 的假阳性**——它只做文本匹配就断言「`engine.correction` 无同步」，实际 `PinyinEngine.swift:17-23` 已用 `NSLock` 包住 getter/setter，Bool 竞争已消除。这里主动更正自己上一轮的工具。

## 本轮实测

| 命令 | 结果 |
|---|---|
| `SuspendReinit/run.sh` | **TC-1 已修**：`start#1 -> shutdown#1`，无第二次 start；脚本按设计以 exit 1 报 "NOT REPRODUCED" |
| `KeychainDelete/run.sh` | 漂移保护拦下（源码已变），符合预期；`kcDelete` 已从 Bus.swift 完全移除 |
| `swift test --disable-sandbox` | **36 tests / 1 failure**（23:46 那次是 3 failures，结果漂移，见下） |
| `Round3/repro.py` | 三处新回归全部 REPRODUCED |
| `static_checks.py` (v2) | 13/13 CONFIRMED |

## 阻断：单测始终有红灯

- **23:46 快照**：`36 tests / 3 failures`，全部来自本轮新增的 `testLongInputKeepsRealWords`：
  `nihaozhongguo` 首选变 `["不要中国","击败中国","击败中国队","渤海中部","你好重"]`，4 音节没被补丁 `rime-adjacency-correction.patch:173` 的 `SyllableCount() > 2 → DisableCorrection()` 拦住。
- **00:22 最新快照**：`36 tests / 1 failure`，换成 `testShortTypoStillCorrects`：
  `bihao` 的候选 `["必好","不好","必要","你好","符号"]`，「你好」掉到第 4 位，断言要求前 3。

两次之间 `git diff --stat` 与测试源码都未变，**结果却从 3 failures 变 1 failure**；`testLongInputKeepsRealWords` 由红转绿、`testShortTypoStillCorrects` 由绿转红。可确定的事实是：(1) 当前仍有 CI 红灯；(2) 测试依赖 `Sources/Pinyin/RimeData/`（词库/prism/gram）和 `RimeFFI.xcframework`——两者都是 `ios/.gitignore:6` 忽略、`build-data.sh` / `build-xcframework.sh` 本地生成的产物，**不在版本控制里**，同一份源码在不同机器/不同构建产物下结论不可复现。建议把产物校验（VERSION / prism 哈希）纳入测试前置，或 CI 里显式跑一次两个构建脚本再测。

另外审查期间一度出现未纳管的 `ProbeTests.swift`（9 个纯 print、零断言、还编译不过），随后被删除。工作区在整个审查过程中持续变动（diff 从 950/+143 变到 991/+145），本报告以 **00:22 快照**为准。

## 三处新回归（`Round3/repro.py`，均带源码漂移保护）

**R1  写失败保留旧值 + `blob()` 钥匙串优先 → 读到过期实时状态。** 上一轮反例的反事实（去掉 `kcDelete`）被直接采纳了，但没处理读优先级：`Bus.write` 先写剪贴板 V2、再 `kcWrite`；一次瞬时失败后钥匙串仍是 V1，而 `blob():196` **优先返回钥匙串**。实测：修复前该场景读 V2，修复后读 V1。`state.json` 的 `updatedAt` 变旧会让键盘误判主 App 存活、句子进度卡住。`noKeychain` 只排除了 `clipboard.json`，`history.json` 同样会因大 payload 写失败而卡在旧值。最小修法：读侧按 `updatedAt`/seq 取较新者，或剪贴板优先、钥匙串仅作重启兜底。

**R2  `pollMisses >= 6 → alive = false` 是不可达分支。** `Bus.read():82-84` 在 `blob` 为 nil 时回落本进程 `cache`；键盘 `viewWillAppear` 已成功读过一次 state，cache 永不为空。即使把钥匙串/剪贴板/落盘副本全部清空，仿真 20 次轮询 `LiveState.load()` 返回 nil 的次数仍是 **0**。真正让 `alive` 变 false 的是新增的 stale probe，不是 `pollMisses`。所以 `testAliveCorrectionAfterAppKilled` 通过**不能**证明这条分支有效；它应删掉或改成基于 `updatedAt` 的判定。

**R3  画中画正常待机变成每 ~6s 一轮的跨进程心跳。** `beat()` 不 `publish`、`checkIdle()` 只在到点 `disarm`，待机期 `state.updatedAt` 长时间不变；而 `pollState` 新增 `VK.now - s.updatedAt > 6 && ... → sendPing(.probe)`，主 App 收到 ping 后 `drain(); publish()` 刷新时间戳，于是自持循环。仿真 120 秒 **18 次 probe**（时刻 6.5 / 13.0 / 19.5 …），每轮：键盘 post → 主 App 同步读 cmd.json → 异步写 state.json + post → 键盘同步读 state.json。`sendPing(.probe)` 的 0.5s 超时会置 `alive=false`，主 App 在后台且 `busQueue` 排队时 state 晚到，**实心麦克风会周期性闪一下空心**。`PROTOCOL.md` 仍把 ping 定义为「点麦克风前确认主 App 活着」，未记载这条心跳。

## 仍未修 / 新发现（v2 判定）

- **OPEN-1** `CommandQueue.send` 仍补发两次通知，`drain()` 的 `Bus.read` 仍在 `guard !cmds.isEmpty` 之前；本轮只删了两条计时日志，没减少 IPC。
- **OPEN-2** `PROTOCOL.md:5,9` 仍写「只靠 App Group `group.do.j3.voicekey`」，与剪贴板+钥匙串实现矛盾；文件表未写 `noKeychain` 与持久化差异。
- **OPEN-3** `Bus.dir` / `logURL` 仍直接取未校验的 `containerURL`；**OPEN-4** 14 个构建硬依赖仍未纳管。
- **NEW-1** `Views.swift:230` `let m = pipOn ? 0 : session.config.idleMinutes` —— 画中画会话页显示「不会自动结束，需手动结束」，但实际默认 30 分钟自动结束；同文件 :158 的说明文字反而写对了。
- **NEW-2** `Views.swift:637` 的 `.onDelete` 仍允许删 `status`，而 preview(:659) 与 `applyToolbar(:1184)` 依赖它做左右分区，删掉会塌陷。
- **NEW-3** 新增 `testCorrectionToggleUnderTyping` 零断言，默认 `swift test` 下空跑（需 `--sanitize=thread` 才有意义）。**NEW-5** `testPreedit` 仍手动改回 `engine.correction` 而非 `defer`，用例失败会污染共享单例。
- PiP 新增的 `testPipIdleReminderAndRenew` / `testAliveCorrectionAfterAppKilled` 断言方向正确（补上了提醒、续期、`endReason: idle`、变空心），但**本轮没有给出真机运行结果**；`-idlesec 0` 对画中画无效（`pipSeconds` 已独立），该参数在 `testAliveCorrectionAfterAppKilled` 里是空操作。

## 结论

不建议以「都修完了」结案。优先级：**① 让 `swift test` 稳定全绿并解释/消除结果漂移**（当前 36 tests / 1 failure，是 CI 红灯，不是意见分歧）；**② 处理 R1 的读侧新鲜度**（实时状态读旧值比剪贴板历史丢失更严重）；**③ 收敛 R3 的常态心跳与 alive 闪烁**；④ 清理 R2 死代码、NEW-1/NEW-2 的 UI 一致性、OPEN-1~4。本轮只做审查与新增复现脚本，未改动任何生产代码。
