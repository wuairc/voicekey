import Foundation

/// 记录 PinyinEngine.start / shutdown 的调用次数与顺序
public final class EngineProbe {
    public static let shared = EngineProbe()
    private let lock = NSLock()
    private var _starts = 0
    private var _shutdowns = 0
    private var _trace: [String] = []

    public func started() {
        lock.lock(); defer { lock.unlock() }
        _starts += 1
        _trace.append("start#\(_starts)")
    }
    public func shutdown() {
        lock.lock(); defer { lock.unlock() }
        _shutdowns += 1
        _trace.append("shutdown#\(_shutdowns)")
    }
    public var starts: Int { lock.lock(); defer { lock.unlock() }; return _starts }
    public var shutdowns: Int { lock.lock(); defer { lock.unlock() }; return _shutdowns }
    public var trace: [String] { lock.lock(); defer { lock.unlock() }; return _trace }
    public func waitForShutdown(_ n: Int, timeout: TimeInterval = 2) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            lock.lock(); let v = _shutdowns; lock.unlock()
            if v >= n { return true }
            usleep(1000)
        }
        return false
    }
}

public enum PinyinLayout: Hashable {
    case qwerty
    case t9
    case shuangpin(String)
}

public struct PinyinCandidate: Equatable {
    public let text: String
    public let comment: String
    public init(text: String, comment: String = "") { self.text = text; self.comment = comment }
}

public final class PinyinEngine {
    public static var defaultUserDirectory: URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }
    public static let probe = EngineProbe.shared
    public var correction = true

    /// 与真实实现一致：shutdown() 之后 shared == nil，再 start() 会新建实例并重新 initialize
    public static func start(userDirectory: URL) throws -> PinyinEngine {
        probe.started()
        return PinyinEngine()
    }
    public static func shutdown() { probe.shutdown() }
    private init() {}
}

public final class PinyinSession {
    public let layout: PinyinLayout
    private let engine: PinyinEngine
    private var input = ""

    public init(engine: PinyinEngine, layout: PinyinLayout) {
        self.engine = engine
        self.layout = layout
    }
    public var isComposing: Bool { !input.isEmpty }
    public var confirmed: String { "" }
    public var candidates: [PinyinCandidate] { [] }
    public var pinyinOptions: [String] { [] }
    public var preedit: (picked: [String], guess: [String]) { ([], []) }
    public func type(_ key: Character) { input.append(key) }
    public func type(_ key: String) { input.append(key) }
    public func clear() { input = "" }
    public func candidates(from start: Int, limit: Int) -> [PinyinCandidate] { [] }
    public func select(_ index: Int) -> String? { nil }
    public func select(absolute index: Int) -> String? { nil }
    public func pickPinyin(_ p: String) {}
    public func deleteBackward() -> Bool { guard !input.isEmpty else { return false }; input.removeLast(); return true }
    public func commitRaw() -> String { let s = input; input = ""; return s }
}
