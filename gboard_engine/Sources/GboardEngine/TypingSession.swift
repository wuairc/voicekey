import Foundation
import CoreGraphics

/// 一次按键：字母或分词符 `'`，连同手指落点。
/// `point` 用键位矩形的坐标系；nil 表示落在键中心。
public struct TypedKey: Equatable, Sendable {
    public let key: Character
    public let point: CGPoint?

    public init(_ key: Character, point: CGPoint? = nil) {
        self.key = key
        self.point = point
    }
}

/// 一个输入框里的拼音组字会话，只在主线程使用。
///
/// 输入是一串按键，分词符 `'` 把它切成几段；候选永远是第一段的：
/// 选一个只覆盖第一段开头的词，它就成为「已选定」，后面的按键继续组字；
/// 选一个覆盖整段的词，就轮到下一段；最后一段选完，`select` 返回要上屏的全部文字。
public final class TypingSession {
    public let engine: PinyinEngine
    /// 输入方式。一个引擎可以同时挂全拼、双拼两个会话，哪个在解码，引擎就用哪个的参数
    public let mode: PinyinMode

    /// 还没选定部分的原始按键
    public private(set) var keys: [TypedKey] = []
    /// 已选定的字词，以及它们原来的按键（退格时放回去）
    private var selected: [(text: String, keys: [TypedKey])] = []
    /// 第一段的候选
    public private(set) var candidates: [Candidate] = []
    /// 未选定部分的读音：每段取字面候选的音节，拼不出音节的字母原样保留
    public private(set) var pendingSyllables: [String] = []

    public init(engine: PinyinEngine, mode: PinyinMode? = nil) {
        self.engine = engine
        self.mode = mode ?? engine.config.mode
    }

    /// 已选定的文字
    public var confirmed: String { selected.map(\.text).joined() }
    public var isComposing: Bool { !keys.isEmpty || !selected.isEmpty }
    /// 未选定部分按分词符切开的各段
    public private(set) var segments: [[TypedKey]] = []

    /// 邻键纠错（见 `PinyinEngine.correction`）；改变后重新出候选
    public var correction: Bool {
        get { engine.correction }
        set {
            guard engine.correction != newValue else { return }
            engine.correction = newValue
            refresh()
        }
    }

    /// 按一个键：收 a–z 与 `'`；开头或紧跟分词符的 `'` 忽略
    public func type(_ k: TypedKey) {
        let ok = k.key.isASCII && k.key.isLowercase || k.key == "'"
        guard ok, !(k.key == "'" && (keys.isEmpty || keys.last?.key == "'")) else { return }
        keys.append(k)
        refresh()
    }

    /// 删最后一个按键；按键删光后再删，退回最后选定的词。没在组字返回 false
    @discardableResult
    public func deleteBackward() -> Bool {
        guard isComposing else { return false }
        if !keys.isEmpty {
            keys.removeLast()
            while keys.last?.key == "'" { keys.removeLast() }
        } else if let last = selected.popLast() {
            keys = last.keys
        }
        refresh()
        return true
    }

    /// 选当前候选里的第 `index` 个。还有没组完的按键返回 nil，整段选完返回要上屏的文字
    public func select(_ index: Int) -> String? {
        guard let c = candidates.indices.contains(index) ? candidates[index] : nil, let first = segments.first else { return nil }
        if c.covered < first.count {
            // 只选了开头几个键的词：记下，剩下的按键接着组字
            selected.append((c.text, Array(first[..<c.covered])))
            keys.removeFirst(c.covered)
            refresh()
            return nil
        }
        selected.append((c.text, first))
        keys.removeFirst(first.count)
        // 段与段之间的分词符随这一段一起消掉
        while keys.first?.key == "'" { keys.removeFirst() }
        guard keys.isEmpty else {
            refresh()
            return nil
        }
        let text = confirmed
        clear()
        return text
    }

    /// 不选词，上屏已选定的字加剩下的字母（分词符去掉）
    public func commitRaw() -> String {
        let text = confirmed + keys.map { $0.key == "'" ? "" : String($0.key) }.joined()
        clear()
        return text
    }

    public func clear() {
        keys = []
        selected = []
        segments = []
        candidates = []
        pendingSyllables = []
    }

    /// 从第 `start` 个起最多 `limit` 个候选
    public func candidates(from start: Int, limit: Int) -> [Candidate] {
        guard start >= 0, limit > 0 else { return [] }
        return Array(candidates.dropFirst(start).prefix(limit))
    }

    private func decode(_ segment: [TypedKey]) -> [Candidate] {
        guard !segment.isEmpty else { return [] }
        if engine.config.mode != mode {
            var config = engine.config
            config.mode = mode
            engine.updateConfig(config)
        }
        let alts = segment.map { engine.alternatives(for: $0) }
        return engine.decode(alternatives: alts, hits: segment.map(\.key))
    }

    /// 重新出候选（外部改了引擎设置之后调用）
    public func refresh() {
        segments = [[]]
        for k in keys {
            if k.key == "'" { segments.append([]) } else { segments[segments.count - 1].append(k) }
        }
        candidates = decode(segments[0])
        pendingSyllables = []
        for (i, seg) in segments.enumerated() {
            let list = i == 0 ? candidates : decode(seg)
            if let c = list.first(where: { $0.isLiteral && $0.kind != .raw && $0.covered == seg.count }) {
                pendingSyllables += c.pinyin.split(separator: " ").map(String.init)
            } else {
                pendingSyllables += seg.map { String($0.key) }
            }
        }
    }
}
