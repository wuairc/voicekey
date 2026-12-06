import GboardEngine
import os
import UIKit

/// 键盘一出现就在后台加载词典、预热当前输入方式，避开首键的加载；之后只在主线程使用
enum PinyinLoader {
    private static let queue = DispatchQueue(label: "com.panic42.voicekey.pinyin", qos: .userInitiated)
    private static var engine: PinyinEngine?
    private static var sessions: [PinyinMode: TypingSession] = [:]
    /// 本进程加载词典的耗时（毫秒），未加载为 nil
    private(set) static var loadMs: Double?

    static func warm(_ mode: PinyinMode) {
        queue.async {
            suspended = false
            if let s = make(mode) { _ = s.candidates(from: 0, limit: 1) }
            _ = engine?.decode(letters: "nihao")
        }
    }

    /// 邻键纠错开关：改变后现有组字按新设置重新出候选
    static func setCorrection(_ on: Bool) {
        queue.async {
            guard desiredCorrection != on else { return }
            desiredCorrection = on
            engine?.correction = on
            sessions.values.forEach { $0.refresh() }
        }
    }

    private static var desiredCorrection = true

    /// 暂停后到下次 warm 之前拒绝新建引擎：收起键盘时 suspend 之后的同步访问
    /// （syncMarked / render 都会问 composer）否则会立刻把词典重新加载回来
    private static var suspended = false

    /// 键盘收起时释放词典（键盘扩展的内存上限很低，留着占内存）
    static func suspend() {
        queue.async {
            suspended = true
            sessions.removeAll()
            engine = nil
        }
    }

    /// 主线程取会话；后台还没加载完就等它
    static func session(_ mode: PinyinMode) -> TypingSession? {
        queue.sync { make(mode) }
    }

    /// 主线程取引擎（英文状态只查英文词典，不分全拼 / 双拼）
    static func anyEngine() -> PinyinEngine? {
        queue.sync { make(.quanpin)?.engine }
    }

    /// 词典与音节表随键盘扩展打包（project.yml 里作为资源文件）
    private static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle(for: Composer.self).url(forResource: name, withExtension: ext)
    }

    private static func make(_ mode: PinyinMode) -> TypingSession? {
        guard !suspended else { return nil }
        if let s = sessions[mode] { return s }
        let t0 = CACurrentMediaTime()
        if engine == nil {
            guard let dict = resource("rime_ice_core", "bin"), let table = resource("pinyin_table", "tsv") else {
                Bus.log("pinyin dictionary missing")
                return nil
            }
            // 英文词典是可选的：没打进来就没有英文候选，拼音照常
            let english = resource("english", "bin")
            do {
                var config = EngineConfig()
                config.mode = mode
                let e = try PinyinEngine(dictionaryURL: dict, tableURL: table, englishURL: english, config: config)
                e.correction = desiredCorrection
                engine = e
                Bus.log("pinyin init \(Int((CACurrentMediaTime() - t0) * 1000))ms")
            } catch {
                Bus.log("pinyin engine failed: \(error)")
                return nil
            }
        }
        guard let engine else { return nil }
        let s = TypingSession(engine: engine, mode: mode)
        s.correction = desiredCorrection
        sessions[mode] = s
        loadMs = (loadMs ?? 0) + (CACurrentMediaTime() - t0) * 1000
        return s
    }
}

/// 打字面板的组字：按键落点交给 GBoard 引擎，出候选；各操作返回要上屏的文字
final class Composer {
    /// 当前输入方式：全拼或小鹤双拼
    var mode: PinyinMode = .quanpin {
        willSet {
            guard newValue != mode else { return }
            clear()
            sessionLoaded = false
        }
    }
    /// 字母键在按键区里的位置；落点和它用同一个坐标系，引擎据此算按到了哪个键的附近
    var layout: [KeyRect] = []

    private var live: TypingSession? { sessionLoaded ? PinyinLoader.session(mode) : nil }
    private var sessionLoaded = false

    var isComposing: Bool { live?.isComposing == true }

    /// 候选栏首页
    var candidates: [String] { live?.candidates.map(\.text) ?? [] }

    /// 跨页读候选，展开候选用
    func candidates(from start: Int, limit: Int) -> [String] {
        if isEnglishTyping { return Array(englishList.dropFirst(start).prefix(limit).map(\.text)) }
        return live?.candidates(from: start, limit: limit).map(\.text) ?? []
    }

    /// 候选文字：中文是拼音候选，英文状态是英文联想
    var candidateTexts: [String] {
        isEnglishTyping ? englishList.map(\.text) : (live?.candidates ?? []).map(\.text)
    }

    /// 预编辑：已选定的字、未选定部分的读音
    var preedit: (confirmed: String, picked: [String], guess: [String]) {
        (live?.confirmed ?? "", [], live?.pendingSyllables ?? [])
    }

    private func use() -> TypingSession? {
        sessionLoaded = true
        guard let s = PinyinLoader.session(mode) else { return nil }
        if s.engine.layout != layout, !layout.isEmpty { s.engine.setLayout(layout) }
        return s
    }

    /// 字母键：组字收 a–z 与 `'`（分词）；`point` 是手指落点，没给（旁白激活）就当落在键中心
    func type(_ key: Character, at point: CGPoint?) {
        use()?.type(TypedKey(key, point: point))
    }

    /// 组字中删一键；没在组字返回 false
    func deleteBackward() -> Bool {
        live?.deleteBackward() ?? false
    }

    /// 选候选（跨页序号），整段选完返回上屏文字
    func select(_ index: Int) -> String? {
        live?.select(index)
    }

    /// 连续选首选直到组字结束（标点、0 之前用）；拼不出词的部分原样上屏字母
    func confirmAll() -> String {
        guard let s = live, s.isComposing else { return "" }
        var out = ""
        for _ in 0..<40 where s.isComposing && !s.candidates.isEmpty {
            out += s.select(0) ?? ""
        }
        return s.isComposing ? out + s.commitRaw() : out
    }

    /// 不选词，上屏已选定的字加拼音字母
    func commitRaw() -> String {
        live?.commitRaw() ?? ""
    }

    func clear() {
        if live?.isComposing == true { live?.clear() }
        clearEnglish()
    }

    // MARK: 英文状态

    /// 英文状态下打的字母。字母已经原样进了输入框，这里只记下来出联想：补全、纠错
    private var english: [TypedKey] = []
    private(set) var englishCapitalised = false
    private var englishList: [Candidate] = []

    /// 英文状态下正在打一个词
    var isEnglishTyping: Bool { !english.isEmpty }
    /// 英文状态到目前为止打的字母
    var englishTyped: String { english.map { String($0.key) }.joined() }
    var englishCandidates: [Candidate] { englishList }

    /// 英文状态按了一个字母键。`capitalised`：这个字母是大写上屏的
    func typeEnglish(_ c: Character, at point: CGPoint?, capitalised: Bool) {
        if english.isEmpty { englishCapitalised = capitalised }
        english.append(TypedKey(Character(c.lowercased()), point: point))
        refreshEnglish()
    }

    /// 英文状态删了一个字母
    func popEnglish() {
        guard !english.isEmpty else { return }
        english.removeLast()
        refreshEnglish()
    }

    func clearEnglish() {
        english = []
        englishList = []
        englishCapitalised = false
    }

    /// 第 `index` 个英文候选，按打字时的大小写习惯写回（开头大写的词保持开头大写）
    func englishCandidate(_ index: Int) -> String? {
        guard englishList.indices.contains(index) else { return nil }
        let text = englishList[index].text
        return englishCapitalised ? text.prefix(1).uppercased() + text.dropFirst() : text
    }

    /// 按空格时要不要改成纠错词：只有打的字母本身不是词、而排第一的是一个只差一处的词时才改
    /// （`teh` → `the`）。补全词（`hel` → `hello`）不自动替换。
    func englishAutocorrection() -> String? {
        guard let first = englishList.first, first.kind == .word, first.substitutions == 1, first.text != englishTyped,
              !englishList.contains(where: { $0.text == englishTyped && $0.substitutions == 0 && $0.kind == .word }) else { return nil }
        return englishCandidate(0)
    }

    private func refreshEnglish() {
        sessionLoaded = true
        guard !english.isEmpty, let e = PinyinLoader.anyEngine() else {
            englishList = []
            return
        }
        if e.layout != layout, !layout.isEmpty { e.setLayout(layout) }
        englishList = e.decodeEnglish(english)
    }
}

/// 按键耗时与内存；测试打开 metrics 时显示在键盘上供 UITest 读取
enum TypingStats {
    private static var total: [Double] = []
    private static var engine: [Double] = []
    private(set) static var first: (engine: Double, total: Double)?
    private static var t0 = 0.0
    private static var t1 = 0.0

    static func begin() { t0 = CACurrentMediaTime(); t1 = t0 }
    /// 引擎部分结束
    static func engineDone() { t1 = CACurrentMediaTime() }
    /// 界面已刷新并完成布局
    static func end() {
        let now = CACurrentMediaTime()
        let e = (max(t1, t0) - t0) * 1000, t = (now - t0) * 1000
        if first == nil { first = (e, t) }
        engine.append(e)
        total.append(t)
    }

    static func reset() {
        total = []
        engine = []
    }

    static var summary: String {
        func q(_ a: [Double], _ p: Double) -> Double {
            let s = a.sorted()
            return s.isEmpty ? -1 : s[min(s.count - 1, Int(Double(s.count) * p))]
        }
        return String(format: "keys=%d load=%.1f first=%.1f/%.1f p50=%.1f p95=%.1f max=%.1f eng50=%.2f eng95=%.2f mem=%.1f peak=%.1f avail=%.0f",
                      total.count, PinyinLoader.loadMs ?? -1, first?.engine ?? -1, first?.total ?? -1,
                      q(total, 0.5), q(total, 0.95), total.max() ?? -1, q(engine, 0.5), q(engine, 0.95),
                      Bus.footprintMB(), peakMB(), Double(os_proc_available_memory()) / 1_048_576)
    }

    /// 进程生命周期内 phys_footprint 峰值（jetsam 按此判定）
    static func peakMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Double(info.ledger_phys_footprint_peak) / 1_048_576 : -1
    }
}
