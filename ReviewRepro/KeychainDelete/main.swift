import Foundation

// Bus.swift:109-124、156-179、185-191、201-223 的等价可注入版本。
// 唯一替换：SecItemCopyMatching / SecItemUpdate / SecItemAdd / SecItemDelete -> 内存字典；
//           UIPasteboard / localStore -> 字典。分支结构与判定条件逐行照抄。
// run.sh 会校验真实源码里的这些行仍在，避免脚本静默过期。

enum KC {
    static var items: [String: Data] = [:]
    static var failNextWrite: String? = nil     // 注入 SecItemUpdate/Add 的非成功返回码
    static var deleteCount = 0
    static func read(_ f: String) -> Data? { items[f] }
    static func write(_ f: String, _ d: Data) -> Bool {
        if let why = failNextWrite {
            failNextWrite = nil
            print("    kcWrite 返回 false (\(why))")
            return false
        }
        items[f] = d
        return true
    }
    static func delete(_ f: String) {
        deleteCount += 1
        items[f] = nil
        print("    kcDelete(\(f))  ← 钥匙串里的整份文件被删")
    }
}

var pasteboard: [String: Data] = [:]           // 命名 UIPasteboard(name:create:)，默认非持久
var localStore: [String: Data] = [:]           // 主 App 的 Application Support 副本
let keychainLimit = 8192
let persistedFiles: Set<String> = ["config.json", "history.json", "typing.json"]

/// Bus.write 的后半段（:109-124）+ persist(:185-189)。fixed = true 时模拟「失败不删」的最小改法。
func busWrite(_ d: Data, _ file: String, fromKeyboard: Bool = true, fixed: Bool = false) {
    pasteboard[file] = d                                    // :110 先写剪贴板
    if d.count <= keychainLimit {
        if !KC.write(file, d) {
            if !fixed { KC.delete(file) }                   // :114  ← 争议点
        }
    } else {
        if !fixed { KC.delete(file) }                       // :117  「太大放不进钥匙串，删掉旧值」
    }
    // :186-188 键盘(appex)不落盘；且只落盘白名单里的文件
    if !fromKeyboard, persistedFiles.contains(file) { localStore[file] = d }
}

/// 设备重启：命名剪贴板清空、进程内 cache 清空，只剩钥匙串与 localStore
func reboot() { pasteboard.removeAll() }

/// Bus.blob():202-217 的读优先级：钥匙串 → 命名剪贴板 → 主 App 落盘副本
func busRead(_ file: String) -> Data? {
    KC.read(file) ?? pasteboard[file] ?? localStore[file]
}

func reset() {
    KC.items.removeAll(); KC.failNextWrite = nil; KC.deleteCount = 0
    pasteboard.removeAll(); localStore.removeAll()
}

func item(_ text: String, _ at: Double) -> [String: Any] { ["text": text, "at": at] }
func encode(_ items: [[String: Any]]) -> Data { try! JSONSerialization.data(withJSONObject: items) }

var failures = 0
func expect(_ cond: @autoclosure () -> Bool, _ msg: String) {
    let ok = cond()
    print(ok ? "  PASS  \(msg)" : "  FAIL  \(msg)")
    if !ok { failures += 1 }
}

// ─────────────────────────────────────────────────────────────────────────────
print("S1  「只有 >8KB 的历史才丢，≤8KB 在钥匙串里重启还在」")
print("    构造：先存 3 条短文本（整份 JSON < 8KB），再加入 1 条 3000 字的文本")
reset()
let f = "clipboard.json"
let small = [item("短文本A", 1), item("短文本B", 2), item("短文本C", 3)]
let smallData = encode(small)
busWrite(smallData, f)
print("    3 条短文本：JSON \(smallData.count)B, 钥匙串有值 = \(KC.read(f) != nil)")
expect(KC.read(f) != nil, "前提成立：≤8KB 时钥匙串确实持有副本")

let big = small + [item(String(repeating: "中", count: 3000), 4)]   // 3000 汉字 ≈ 9000B
let bigData = encode(big)
print("    加入 1 条 3000 字后：整份 JSON \(bigData.count)B (> keychainLimit \(keychainLimit))")
busWrite(bigData, f)
expect(KC.read(f) == nil, "超限写入后，钥匙串里连之前 3 条短文本的副本也被删掉了")
reboot()
expect(busRead(f) == nil, "设备重启后 busRead(clipboard.json) == nil：整份历史（含 3 条短文本）丢失")
print("    反事实：把 :117 的 kcDelete 去掉（不需要 seq 信封）")
reset()
busWrite(smallData, f)
busWrite(bigData, f, fixed: true)
reboot()
expect(busRead(f) != nil, "同一场景、仅去掉无条件 kcDelete，重启后历史仍在")

// ─────────────────────────────────────────────────────────────────────────────
print()
print("S2  「kcWrite 失败即删需要两进程毫秒级并发才会出现」")
print("    构造：完全串行，注入一次 SecItemUpdate/Add 失败（errSecInteractionNotAllowed / duplicate）")
reset()
let g = "config.json"
busWrite(Data("v1".utf8), g, fromKeyboard: false)
expect(KC.read(g) == Data("v1".utf8), "前提成立：v1 已在钥匙串，且主 App 有落盘副本")
KC.failNextWrite = "errSecInteractionNotAllowed（瞬时失败，或并发 duplicate）"
busWrite(Data("v2".utf8), g, fromKeyboard: false)
expect(KC.read(g) == nil, "一次普通的写失败就把有效的钥匙串副本删掉了（无需并发）")
expect(localStore[g] == Data("v2".utf8), "本例 v2 仍在主 App 落盘副本里；clipboard.json / 键盘侧写入没有这层兜底")
print("    反事实：只在超限分支删、其余写失败保留旧值")
reset()
busWrite(Data("v1".utf8), g, fromKeyboard: false)
KC.failNextWrite = "errSecInteractionNotAllowed"
busWrite(Data("v2".utf8), g, fromKeyboard: false, fixed: true)
expect(KC.read(g) == Data("v1".utf8), "同一场景、仅改一行，钥匙串副本未被销毁")

print()
print(failures == 0 ? "ALL CHECKS PASSED — 两条争议命题均被确定性反例推翻" : "\(failures) CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
