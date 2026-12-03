import Foundation
import os
import Security
import UIKit
import UniformTypeIdentifiers

/// 进程间传输：Darwin 通知只做信号，内容走 App Group 文件（协议见 ios/PROTOCOL.md）。
/// 没有 App Group（免费个人团队签名拿不到该能力）时退回同团队可见的命名剪贴板，
/// 并在本进程内存留最近一次内容的副本；只有主 App 把要跨重启保留的文件落盘。
enum Bus {
    static let defaultGroup = "group.com.panic42.voicekey"

    /// 实际使用的 App Group。自签/重签工具常把组名改写（如加队伍 ID 后缀），
    /// 因此先试默认组名，打不开再从包内描述文件里找能打开的组；App 与键盘按同一规则选，结果一致。
    static let group: String = {
        resolveGroup(canOpen: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }) {
            var bundles = [Bundle.main.bundleURL]
            if Bundle.main.bundleURL.pathExtension == "appex" {   // 扩展再参考宿主 App 的描述文件
                bundles.append(Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent())
            }
            return bundles.flatMap(provisionedGroups)
        }
    }()

    /// 默认组能打开就用；否则候选去重后按（以默认组开头 > 含 voicekey > 字典序）取第一个能打开的，都不行回到默认组
    static func resolveGroup(canOpen: (String) -> Bool, candidates: () -> [String]) -> String {
        if canOpen(defaultGroup) { return defaultGroup }
        var seen = Set<String>()
        let unique = candidates().filter { seen.insert($0).inserted }
        func rank(_ g: String) -> Int {
            g.hasPrefix(defaultGroup) ? 0 : g.lowercased().contains("voicekey") ? 1 : 2
        }
        let sorted = unique.sorted { (rank($0), $0) < (rank($1), $1) }
        return sorted.first(where: canOpen) ?? defaultGroup
    }

    /// 包内 embedded.mobileprovision 声明的 App Group
    static func provisionedGroups(in bundleURL: URL) -> [String] {
        guard let data = try? Data(contentsOf: bundleURL.appendingPathComponent("embedded.mobileprovision")),
              let s = String(data: data, encoding: .isoLatin1),
              let a = s.range(of: "<?xml"), let b = s.range(of: "</plist>"), a.lowerBound < b.lowerBound,
              let xml = String(s[a.lowerBound..<b.upperBound]).data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any],
              let ent = plist["Entitlements"] as? [String: Any]
        else { return [] }
        return ent["com.apple.security.application-groups"] as? [String] ?? []
    }

    /// 协议文件目录
    static let root: URL? = {
        guard let c = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let u = c.appendingPathComponent("Library/Application Support/VoiceKey", isDirectory: true)
        do { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) } catch { return nil }
        return u
    }()

    /// 日志放 Library/Caches 下，devicectl 才能拉取
    static let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
        .appendingPathComponent("Library/Caches", isDirectory: true)

    private static var handlers: [String: () -> Void] = [:]
    private static let center = CFNotificationCenterGetDarwinNotifyCenter()

    static func post(_ name: String) {
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }

    /// 主线程调用；回调在主线程
    static func observe(_ name: String, _ block: @escaping () -> Void) {
        handlers[name] = block
        CFNotificationCenterAddObserver(center, nil, { _, _, n, _, _ in
            guard let n = n?.rawValue as String? else { return }
            DispatchQueue.main.async { Bus.handlers[n]?() }
        }, name as CFString, nil, .deliverImmediately)
    }

    static func read<T: Decodable>(_ type: T.Type, _ file: String) -> T? {
        let d: Data?
        if let got = blob(file) {
            remember(file, got)
            d = got
        } else {
            d = cached(file)
        }
        guard let d else { return nil }
        return try? JSONDecoder().decode(type, from: d)
    }

    /// 命名剪贴板偶发读不到（写入与通知有竞争），用本进程最近一次成功读到的内容兜底，避免界面闪一下
    private static let cacheLock = NSLock()
    private static var cache: [String: Data] = [:]
    private static func cached(_ file: String) -> Data? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return cache[file]
    }
    private static func remember(_ file: String, _ d: Data) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        cache[file] = d
    }

    static func write<T: Encodable>(_ value: T, _ file: String) {
        guard let d = try? JSONEncoder().encode(value) else { return }
        if let u = root?.appendingPathComponent(file) {
            do { try d.write(to: u, options: .atomic) } catch { log("write \(file) failed: \(error)") }
            return
        }
        // 无 App Group：命名剪贴板 + 共享钥匙串双通道，本进程内存留副本。
        // 不在键盘进程落盘 / 写 UserDefaults：扩展被挂起时还持有文件锁会被 RunningBoard 以 0xDEAD10CC 杀掉。
        let t = CFAbsoluteTimeGetCurrent()
        pasteboard(file)?.setData(d, forPasteboardType: fallbackType)
        if keychainReady, !noKeychain.contains(file) {
            let k = CFAbsoluteTimeGetCurrent()
            // 写失败（锁屏 / 偶发错误）保留旧值，等下次成功再覆盖；不删，避免把有效副本一起丢掉
            kcWrite(file, d)
            slow("kc.write \(file)", k, bytes: d.count)
        }
        remember(file, d)
        persist(file, d)
        slow("pb.write \(file)", t, bytes: d.count)
    }

    // MARK: - 共享钥匙串

    private static let kcService = "com.panic42.voicekey.bus"
    private static let kcGroup = "8SQMR3NL7G.com.panic42.voicekey.shared"

    /// 两个 target 的 entitlements 声明了同一个 keychain-access-groups，启动时探一次
    private static let keychainReady: Bool = {
        guard root == nil else { return false }
        // 用唯一 account，避免主 App 和键盘同时冷启动时互相覆盖/抢到 duplicate
        let base: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: kcService,
            kSecAttrAccount: "__probe-\(UUID().uuidString)",
            kSecAttrAccessGroup: kcGroup,
        ]
        var add = base
        add[kSecValueData] = Data("ok".utf8)
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        let st = SecItemAdd(add as CFDictionary, nil)
        if st == errSecSuccess { SecItemDelete(base as CFDictionary) }
        let ok = st == errSecSuccess || st == errSecDuplicateItem
        log("keychain \(ok ? "ok" : "unavailable \(st)")")
        return ok
    }()

    private static func kcQuery(_ file: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: kcService,
         kSecAttrAccount: file, kSecAttrAccessGroup: kcGroup]
    }

    private static func kcRead(_ file: String) -> Data? {
        var q = kcQuery(file)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    @discardableResult
    private static func kcWrite(_ file: String, _ d: Data) -> Bool {
        let q = kcQuery(file)
        let st = SecItemUpdate(q as CFDictionary, [kSecValueData: d] as CFDictionary)
        if st == errSecSuccess { return true }
        guard st == errSecItemNotFound else { return false }
        var add = q
        add[kSecValueData] = d
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// 剪贴板历史是整份数组，可能 20 条 × 5000 字，钥匙串放不下；只走命名剪贴板 + 内存
    /// （代价：重启手机后可能丢；App/键盘重启仍在）
    private static let noKeychain: Set<String> = ["clipboard.json"]

    /// 只有主 App 落盘，且只存需要跨重启保留的少量文件；键盘不碰磁盘
    private static func persist(_ file: String, _ d: Data) {
        guard Bundle.main.bundleURL.pathExtension != "appex", persistedFiles.contains(file),
              let dir = localStore else { return }
        try? d.write(to: dir.appendingPathComponent(file), options: .atomic)
    }

    private static let persistedFiles: Set<String> = ["config.json", "history.json", "typing.json"]

    private static let localStore: URL? = {
        guard let c = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let u = c.appendingPathComponent("VoiceKey", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    /// 读一份内容：App Group 文件 → 命名剪贴板 → 主 App 自己的落盘副本（顺带把副本补回剪贴板）
    private static func blob(_ file: String) -> Data? {
        if let u = root?.appendingPathComponent(file) { return try? Data(contentsOf: u) }
        if keychainReady, !noKeychain.contains(file), let d = kcRead(file) { return d }
        let t = CFAbsoluteTimeGetCurrent()
        var d = pasteboard(file)?.data(forPasteboardType: fallbackType)
        if d == nil {
            // 键盘侧常碰到「通知到了、剪贴板还没提交」：等 3ms 再读一次
            usleep(3000)
            d = pasteboard(file)?.data(forPasteboardType: fallbackType)
        }
        slow("pb.read \(file)", t, bytes: d?.count ?? -1)
        if let d { return d }
        if let u = localStore?.appendingPathComponent(file), let d = try? Data(contentsOf: u) {
            pasteboard(file)?.setData(d, forPasteboardType: fallbackType)
            remember(file, d)
            return d
        }
        // 旧版本把副本写在 UserDefaults 里，读一次迁移过来（不再写 UserDefaults）
        guard let d = UserDefaults.standard.data(forKey: "vk.bus." + file) else { return nil }
        pasteboard(file)?.setData(d, forPasteboardType: fallbackType)
        remember(file, d)
        persist(file, d)
        return d
    }

    /// 剪贴板通道慢过一次 80ms 就记一笔，方便定位卡顿
    private static func slow(_ what: String, _ t: CFAbsoluteTime, bytes: Int) {
        let ms = Int((CFAbsoluteTimeGetCurrent() - t) * 1000)
        if ms >= 80 { log("\(what) \(bytes)B \(ms)ms") }
    }

    /// 命名剪贴板：同一团队签名的主 App 与键盘按名字共享，不动系统剪贴板
    private static func pasteboard(_ file: String) -> UIPasteboard? {
        UIPasteboard(name: UIPasteboard.Name("com.panic42.voicekey." + file), create: true)
    }

    private static let fallbackType = UTType.json.identifier

    static func log(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        let line = "\(f.string(from: Date())) [\(Bundle.main.bundleURL.pathExtension)] \(s)\n"
        print(line, terminator: "")
        // 键盘扩展不落盘：扩展被挂起时持有文件锁会被 RunningBoard 以 0xDEAD10CC 杀掉。
        // 走统一日志（os_log）方便 idevicesyslog / Console 看键盘侧发生了什么。
        guard Bundle.main.bundleURL.pathExtension != "appex" else {
            Logger(subsystem: "com.panic42.voicekey", category: "bus").log("\(s, privacy: .public)")
            return
        }
        guard let url = logURL, let d = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(d)
            try? h.close()
        } else {
            do { try d.write(to: url) } catch { print("log write failed: \(error)") }
        }
    }

    /// 有 App Group 时写共享容器；没有（免费个人团队）时写本进程 Caches，devicectl 可拉取
    private static let logURL: URL? = {
        if let dir { return dir.appendingPathComponent("log.txt") }
        guard let c = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let u = c.appendingPathComponent("log.txt")
        if let a = try? FileManager.default.attributesOfItem(atPath: u.path), (a[.size] as? Int ?? 0) > 2_000_000 {
            try? FileManager.default.removeItem(at: u)
        }
        return u
    }()

    /// 与 Xcode 内存仪表、jetsam 判定一致的 phys_footprint
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
}
