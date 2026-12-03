#!/usr/bin/env python3
"""第三轮对抗审查：本轮修复引入的三个新问题的确定性复现。

R1  Bus.write 写失败保留旧值 + blob() 钥匙串优先 → 读到过期 state.json（修复前反而能读到新值）
R2  pollState 的 pollMisses 分支不可达：Bus.read 有进程内 cache 兜底，LiveState.load() 几乎永不返回 nil
R3  画中画正常待机时 state.updatedAt 长期不更新 → 键盘每 ~6s 发一次 probe（常态跨进程心跳）

所有分支均为 Bus.swift / KeyboardViewController.swift / Session.swift 当前实现的等价抽取；
guard() 每次校验源码关键行仍在，源码变了就拒绝运行。
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
failures = []


def guard():
    bus = (ROOT / "ios/Shared/Bus.swift").read_text()
    vc = (ROOT / "ios/Keyboard/KeyboardViewController.swift").read_text()
    ses = (ROOT / "ios/App/Session.swift").read_text()
    must = {
        "ios/Shared/Bus.swift": [
            "if keychainReady, !noKeychain.contains(file) {",
            "kcWrite(file, d)",
            "if keychainReady, !noKeychain.contains(file), let d = kcRead(file) { return d }",
            "d = cached(file)",
            'private static let noKeychain: Set<String> = ["clipboard.json"]',
        ],
        "ios/Keyboard/KeyboardViewController.swift": [
            "self.pollMisses += 1",
            "if self.pollMisses >= 6, self.alive {",
            "if VK.now - s.updatedAt > 6, VK.now - self.lastProbe > 5, self.ping == nil {",
        ],
        "ios/App/Session.swift": [
            "busQueue.async {",
            "withTimeInterval: 30, repeats: true) { [weak self] _ in self?.beat() }",
        ],
    }
    for path, lines in must.items():
        src = {"ios/Shared/Bus.swift": bus, "ios/Keyboard/KeyboardViewController.swift": vc,
               "ios/App/Session.swift": ses}[path]
        for line in lines:
            assert line in src, f"源码已变，需重写用例：{path}: {line}"
    # beat() 不 publish
    beat = ses[ses.index("private func beat()"):ses.index("/// iOS 17 的 devicectl")]
    assert "publish(" not in beat, "beat() 现在会 publish，R3 前提不成立"
    print("guard: 三条判定所依赖的源码结构均与当前工作区一致\n")


def check(name, ok, detail):
    print(f"  [{'PASS' if ok else 'FAIL'}] {name}")
    for d in detail:
        print(f"         {d}")
    if not ok:
        failures.append(name)


# ── R1 ──────────────────────────────────────────────────────────────────────
class Bus:
    """Bus.write / Bus.read / blob 的等价实现（只把 SecItem*、UIPasteboard 换成字典）"""

    def __init__(self, fixed_before=False):
        self.kc = {}            # 共享钥匙串
        self.pb = {}            # 命名剪贴板
        self.cache = {}         # 本进程最近一次成功读到的内容（Bus.swift:91-99）
        self.local = {}         # 主 App 落盘副本
        self.keychain_ready = True
        self.no_keychain = {"clipboard.json"}
        self.persisted = {"config.json", "history.json", "typing.json"}
        self.fail_write = False
        self.fixed_before = fixed_before   # True = 复现「修复前」的写失败即删行为

    def write(self, value, file):
        self.pb[file] = value                                   # :110 先写剪贴板
        if self.keychain_ready and file not in self.no_keychain:
            ok = self.kc_write(file, value)                     # :114
            if not ok and self.fixed_before:
                self.kc.pop(file, None)                         # 旧版 :114 kcDelete
        self.cache[file] = value                                # :117 remember

    def kc_write(self, file, value):
        if self.fail_write:
            return False
        self.kc[file] = value
        return True

    def read(self, file):
        # :77-87 read()：blob 读不到时用本进程 cache 兜底
        got = self.blob(file)
        d = got if got is not None else self.cache.get(file)
        return d

    def blob(self, file):
        # :194-217：钥匙串 → 剪贴板 → 落盘副本（读优先级）
        if self.keychain_ready and file not in self.no_keychain and file in self.kc:
            return self.kc[file]
        if file in self.pb:
            return self.pb[file]
        return self.local.get(file)


print("R1  写失败保留旧值 + 钥匙串优先读取 → state.json 读到过期状态")
for label, before in (("修复后（当前实现）", False), ("修复前（写失败即删）", True)):
    b = Bus(fixed_before=before)
    b.write("state#1 updatedAt=100", "state.json")
    b.fail_write = True                                  # 一次瞬时 SecItemUpdate/Add 失败
    b.write("state#2 updatedAt=200", "state.json")
    b.cache.clear()                                      # 模拟读方是另一个进程 / 冷启动
    got = b.read("state.json")
    print(f"  {label}: 剪贴板={b.pb['state.json']}  钥匙串={b.kc.get('state.json')}  → blob 读到 {got}")
    if before:
        check("修复前该场景能读到新值", got == "state#2 updatedAt=200", [])
    else:
        check("修复后反而读到旧值（回归）", got == "state#1 updatedAt=100",
              ["state.json 是实时状态：过期的 updatedAt 会让键盘误判主 App 存活、句子进度卡住",
               "noKeychain 只排除 clipboard.json；history.json 也可能因 payload 过大写失败并卡在旧值"])

# ── R2 ──────────────────────────────────────────────────────────────────────
print()
print("R2  pollMisses >= 6 → alive=false 这条新分支是否可达")
b = Bus()
b.write("state#1", "state.json")
assert b.read("state.json") == "state#1"            # 键盘 viewWillAppear 已读过一次，cache 有值
# 主 App 被杀：清空钥匙串与剪贴板（最坏情况，连持久化副本一起没）
b.kc.clear()
b.pb.clear()
b.local.clear()
misses = 0
for _ in range(20):                                  # 20 次 0.5s 轮询
    if b.read("state.json") is None:                 # LiveState.load() 返回 nil
        misses += 1
print(f"  清空所有持久化通道后，20 次轮询中 LiveState.load() 返回 nil 的次数 = {misses}")
check("pollMisses 分支在本进程内不可达", misses == 0,
      ["Bus.read():82-84 在 blob 为 nil 时回落 cached(file)；键盘启动后已成功读过一次，cache 永不为空",
       "主 App 被杀时 keychain/pasteboard 里的 state.json 也仍在，blob 本身就非 nil",
       "真正让 alive 变 false 的是新增的 stale probe（VK.now - s.updatedAt > 6），不是 pollMisses",
       "testAliveCorrectionAfterAppKilled 通过不能证明 pollMisses 有效"])

# ── R3 ──────────────────────────────────────────────────────────────────────
print()
print("R3  画中画正常待机时的 probe 频率（主 App 活着、无句子、无操作）")
# 事实前提：beat() 只打日志/检查 pip，不 publish；checkIdle() 只在到点时 disarm；
#           publish() 只在状态变化或收到 ping 时调用 → 待机期 updatedAt 长时间不变。
updated_at = 0.0
last_probe = -1e9
probes = []
for i in range(240):                                  # 120 秒，0.5s 一轮询
    t = i * 0.5
    s_age = t - updated_at
    if s_age > 6 and t - last_probe > 5:
        last_probe = t
        probes.append(t)
        # 主 App: Bus.observe(Note.ping) { drain(); publish() } → publish 刷新 updatedAt
        updated_at = t + 0.05
print(f"  120s 内 pollState 主动发出 probe {len(probes)} 次，前 5 个时刻 = {[round(x, 1) for x in probes[:5]]}")
check("正常待机变成每 ~6s 一轮的常态跨进程心跳", len(probes) >= 15,
      [f"平均间隔 ≈ {120 / max(1, len(probes)):.1f}s；每轮：键盘 post(ping) → 主 App drain() 同步读 cmd.json",
       "→ publish() 异步写 state.json + post(state) → 键盘 received() 同步读 state.json",
       "sendPing(.probe) 的 0.5s 超时回调会置 alive=false；若主 App 在后台、busQueue 排队使 state 晚于 0.5s 到达，实心麦克风会周期性闪一下空心",
       "PROTOCOL.md 把 ping 定义为「点麦克风前确认主 App 活着」，未记载这条常态心跳"])

print()
if failures:
    print(f"{len(failures)} 条未按预期复现：{failures}")
    sys.exit(1)
print("ALL REPRODUCED — 三处均为本轮修复引入/遗留的确定性行为")
