#!/usr/bin/env python3
"""争议点源码判定 v2（对应 2026-11-12 23:45 之后的修复）。

v1 的 10 条里有 4 条因修复而失效；v2 重新判定当前源码，并修正 v1 的一处假阳性：
  TC-9 原来只做文本匹配，报「engine.correction 无同步」；实际 PinyinEngine 已加 NSLock。
每条检查直接读当前源码；源码改了输出 CHANGED，不会沿用旧结论。
用法：python3 ReviewRepro/static_checks.py
"""
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
results = []


def check(tc, claim, ok, evidence):
    results.append((tc, claim, ok))
    print(f"[{'CONFIRMED' if ok else 'CHANGED  '}] {tc}  {claim}")
    for line in evidence:
        print(f"           {line}")
    print()


def read(p):
    return (ROOT / p).read_text()


def between(src, start, end):
    a = src.index(start)
    b = src.index(end, a)
    return src[a:b]


vc = read("ios/Keyboard/KeyboardViewController.swift")
typing = read("ios/Keyboard/Typing.swift")
bus = read("ios/Shared/Bus.swift")
proto = read("ios/Shared/Protocol.swift")
session = read("ios/App/Session.swift")
views = read("ios/App/Views.swift")
doc = read("ios/PROTOCOL.md")
engine = read("ios/Pinyin/Sources/Pinyin/PinyinEngine.swift")
pytests = read("ios/Pinyin/Tests/PinyinTests/PinyinTests.swift")
ui = read("ios/UITests/PipStandbyUITests.swift")

# ── 已修，实测确认 ──────────────────────────────────────────────────────────
check(
    "FIX-1", "TC-1 已修：make() 拒绝在 suspend 之后重建引擎",
    "guard !suspended else { return nil }" in typing and "suspended = false" in typing,
    ["Typing.swift:34,39,52：suspend 置 suspended=true，make 直接返回 nil；warm 再置 false",
     "ReviewRepro/SuspendReinit/run.sh 实测：start#1 -> shutdown#1，无第二次 start"],
)
check(
    "FIX-2", "TC-9 已修（v1 假阳性更正）：engine.correction 有 NSLock 保护",
    "private let correctionLock = NSLock()" in engine and "correctionLock.lock()" in engine,
    ["PinyinEngine.swift:17-23 getter/setter 都加锁，Bool 本身不再有数据竞争",
     "v1 的 TC-9 只匹配 `queue.async` + `guard engine.correction`，未检查锁，误报 CONFIRMED",
     "残留：PinyinEngine.shutdown() 后台 finalize 与主线程仍持有的 PinyinSession 并发，未处理"],
)
check(
    "FIX-3", "TC-3/4 已修：Bus.write 不再任何地方删除钥匙串项",
    "kcDelete" not in bus and "noKeychain" in bus,
    ["Bus.swift:111-116 只调用 kcWrite 并忽略返回值；noKeychain 排除 clipboard.json",
     "ReviewRepro/KeychainDelete/run.sh 因漂移保护停止（源码已变），符合预期"],
)
check(
    "FIX-4", "TC-5b / TC-7c / TC-10 已修",
    'Bus.log("cmd #' not in session and "-pipidlesec N" in doc and '"-onboarded", "-typing"' in ui,
    ["Session.drain() 两条同步日志已删",
     "PROTOCOL.md 调试段补了 -pipidlesec，PipStandbyUITests 描述已更新",
     "standby() 去掉了误导性的 \"NO\"，并改用「画中画待命」断言，Setup 失败归因已纠正"],
)

# ── 仍未修 ──────────────────────────────────────────────────────────────────
send = between(proto, "static func send(_ op: Command.Op", "/// 主 App 侧")
drain = between(session, "private func drain()", "private func handle(")
posts = len(re.findall(r"Bus\.post\(VK\.Note\.cmd\)", send))
check(
    "OPEN-1", "TC-5 未修：一条命令仍最多 3 次通知、3 次 drain，每次先同步读 cmd.json",
    posts == 3 and drain.index("Bus.read(") < drain.index("guard !cmds.isEmpty"),
    [f"CommandQueue.send 内 Bus.post(Note.cmd) = {posts}",
     "drain() 的 Bus.read 仍在 `guard !cmds.isEmpty` 之前，后两次通知各多一次同步钥匙串 IPC",
     "本轮只删了计时日志，没有减少通知或把 read 挪走"],
)
check(
    "OPEN-2", "TC-7 未修：PROTOCOL.md 传输段仍与 Bus 实现矛盾",
    "group.do.j3.voicekey" in doc and "只靠 App Group" in doc,
    ["PROTOCOL.md:5 仍写「双方只靠 App Group group.do.j3.voicekey 通信」",
     "PROTOCOL.md:9 仍写「内容：App Group 下 *.json」；文件表也没有 noKeychain / 持久化差异说明"],
)
check(
    "OPEN-3", "TC-7b 未修：dir / logURL 仍不校验可写",
    "static let dir = FileManager.default.containerURL(" in bus and "if let dir { return dir.appendingPathComponent(\"log.txt\") }" in bus,
    ["root(:50-55) 失败返回 nil，但 dir(:58) / logURL(:254-255) 直接取 containerURL"],
)
required = ["ios/Pinyin/patches/rime-adjacency-correction.patch"] + [
    f"ios/Pinyin/rime/vk_sp_{s}.schema.yaml" for s in
    ("abc", "flypy", "jiajia", "mspy", "sogou", "ziguang", "zrm")
] + [f"ios/UITests/{n}.swift" for n in
     ("ClipboardNumericUITests", "KeyboardTypingLifeUITests", "ShuangpinUITests",
      "SpotlightUITests", "VoiceLiveUITests", "VoiceRepeatUITests")]
untracked = [p for p in required
             if subprocess.run(["git", "ls-files", "--error-unmatch", p], cwd=ROOT,
                               capture_output=True).returncode != 0]
check(
    "OPEN-4", "TC-8 未修：构建硬依赖仍未纳管",
    len(untracked) == len(required),
    [f"{len(untracked)}/{len(required)} 个 patch / schema / UITests 仍是 untracked",
     "build-xcframework.sh 依赖 patches/，build-data.sh 依赖 7 个 prism/schema"],
)

# ── 本轮新发现 ──────────────────────────────────────────────────────────────
check(
    "NEW-1", "画中画待机时主 App 副标题仍写「不会自动结束」",
    "let m = pipOn ? 0 : session.config.idleMinutes" in views,
    ["Views.swift:230 画中画一律取 0，subtitle 显示「不会自动结束，需手动结束」",
     "而 Config.pipTimeout 默认为 30 分钟、checkIdle() 每秒会 disarm(.idle)",
     "同一文件 :158 的说明文字反而写了「闲置这么久后自动结束会话」，自相矛盾"],
)
check(
    "NEW-2", "toolbar 仍允许删掉 status（顶栏左右分区依赖它）",
    ".onDelete { offsets in" in views and 'case "status": Text("状态")' in views,
    ["Views.swift:637 onDelete 无 status 保护；:659 preview 靠 status 的 frame(maxWidth:.infinity) 占位",
     "applyToolbar(KeyboardViewController.swift:1184) 只按数组顺序排，删掉 status 后左右分区塌陷",
     "这是第二轮提过、本轮未处理的一条"],
)
check(
    "NEW-3", "新增并发测试无断言，常规 swift test 下永远通过",
    "func testCorrectionToggleUnderTyping()" in pytests
    and "XCTAssert" not in between(pytests, "func testCorrectionToggleUnderTyping()", "func testOpenStart()"),
    ["PinyinTests.swift:401 只有 concurrentPerform，没有任何断言",
     "注释说配 --sanitize=thread 才检查数据竞争；默认 swift test 里是空跑"],
)
check(
    "NEW-4", "noKeychain 只排除 clipboard.json",
    'private static let noKeychain: Set<String> = ["clipboard.json"]' in bus
    and "keychainLimit" not in bus,
    ["删除 keychainLimit 后，history.json（20 条 × 长文本）也会无条件尝试写钥匙串",
     "写失败保留旧值 + blob 钥匙串优先 → 读到旧历史（见 Round3/repro.py R1）"],
)
check(
    "NEW-5", "testPreedit 手动复位 correction 而非 defer",
    "engine.correction = false" in pytests and "engine.correction = true" in pytests
    and "defer { engine.correction = true }" in pytests,
    ["testCorrectionCanBeDisabled 用了 defer（:390），但 testPreedit（:227）仍是改完手动改回",
     "用例中途失败会污染共享单例 engine，影响后续用例"],
)

print("=" * 78)
print(f"{sum(1 for _, _, ok in results if ok)}/{len(results)} 条判定与当前源码一致")
print("注：Round3/repro.py 另给出 R1 stale 读、R2 pollMisses 不可达、R3 常态 probe 心跳的可执行复现")
sys.exit(0 if all(ok for _, _, ok in results) else 1)
