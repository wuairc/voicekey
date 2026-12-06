import Foundation
import CoreGraphics

/// 引擎门面：加载词典与音节表，绑定键盘布局，把点击序列解码成候选。
///
/// 用法：
///
///     let engine = try PinyinEngine(dictionaryURL: ..., tableURL: ...)
///     engine.setLayout(KeyboardLayout.qwerty(keyWidth: 32.5, keyHeight: 42))
///     let candidates = engine.decode(taps: [Tap(point: ..., hitKey: "n"), ...])
public final class PinyinEngine {
    public private(set) var config: EngineConfig
    public let dictionary: PinyinDictionary
    /// 英文词频词典；没加载时候选里没有英文词
    public let englishDictionary: EnglishDictionary?
    private var spatial: SpatialModel
    private var decoder: Decoder
    private let table: PinyinTable

    /// - Parameters:
    ///   - dictionaryURL: `tools/build_dict.py` 生成的 `.bin`
    ///   - tableURL: 同一次构建生成的 `pinyin_table.tsv`
    ///   - englishURL: `tools/build_english.py` 生成的 `english.bin`；给了才带英文候选
    public convenience init(dictionaryURL: URL, tableURL: URL, englishURL: URL? = nil,
                            config: EngineConfig = EngineConfig()) throws {
        let dictionary = try PinyinDictionary(url: dictionaryURL)
        let table = try PinyinTable(url: tableURL)
        self.init(dictionary: dictionary, table: table, englishDictionary: try englishURL.map { try EnglishDictionary(url: $0) },
                  config: config)
    }

    public init(dictionary: PinyinDictionary, table: PinyinTable, englishDictionary: EnglishDictionary? = nil,
                config: EngineConfig = EngineConfig()) {
        self.config = config
        self.dictionary = dictionary
        self.englishDictionary = englishDictionary
        self.table = table
        self.spatial = SpatialModel(keys: KeyboardLayout.qwerty(), config: config.spatial)
        self.decoder = Decoder(dictionary: dictionary, table: table, config: config, englishDictionary: englishDictionary)
    }

    /// 更新配置。模式与空间参数变化时重建解码器与空间模型。
    public func updateConfig(_ newConfig: EngineConfig) {
        let rebuildDecoder = newConfig != config
        let rebuildSpatial = newConfig.spatial != config.spatial
        let keys = spatial.keys
        config = newConfig
        if rebuildSpatial { spatial = SpatialModel(keys: keys, config: newConfig.spatial) }
        if rebuildDecoder {
            decoder = Decoder(dictionary: dictionary, table: table, config: newConfig, englishDictionary: englishDictionary)
        }
    }

    /// 绑定实际键盘布局。必须在 `decode(taps:)` 之前调用一次。
    public func setLayout(_ keys: [KeyRect]) {
        spatial = SpatialModel(keys: keys, config: config.spatial)
    }

    public var layout: [KeyRect] { spatial.keys }

    /// 解码一串真实点击。
    public func decode(taps: [Tap]) -> [Candidate] {
        guard !taps.isEmpty else { return [] }
        var alts: [[KeyAlternative]] = []
        alts.reserveCapacity(taps.count)
        for tap in taps {
            alts.append(spatial.alternatives(at: tap.point, hitKey: tap.hitKey))
        }
        return decoder.decode(alternatives: alts, hits: taps.map(\.hitKey))
    }

    /// 一次按键的候选键：开纠错时按落点算出带权的邻近键，关纠错时只有按到的那个键。
    public func alternatives(for key: TypedKey) -> [KeyAlternative] {
        let f = spatial.keys.first { $0.label == key.key }?.frame
        let point = key.point ?? f.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
        guard correction else { return [KeyAlternative(key: key.key, penalty: 0)] }
        return spatial.alternatives(at: point, hitKey: key.key)
    }

    /// 邻键纠错开关：关掉后每次按键只当作按到的那个键
    public var correction = true {
        didSet {
            if correction != oldValue {
                decoder = Decoder(dictionary: dictionary, table: table, config: config, englishDictionary: englishDictionary)
            }
        }
    }

    /// 直接用候选键序列解码（`TypingSession` 用，避免重复计算空间模型）
    public func decode(alternatives alts: [[KeyAlternative]], hits: [Character]) -> [Candidate] {
        decoder.decode(alternatives: alts, hits: hits)
    }

    /// 只出英文候选：键盘切到英文状态时用。`keys` 是到目前为止打的字母（带落点）。
    public func decodeEnglish(_ keys: [TypedKey]) -> [Candidate] {
        guard !keys.isEmpty else { return [] }
        let alts = keys.map { alternatives(for: $0) }
        return decoder.decodeEnglish(alternatives: alts, hits: keys.map(\.key))
    }

    /// 便捷入口：按一串字母解码，落点取各键中心（相当于零误差点击）。
    public func decode(letters: some StringProtocol) -> [Candidate] {
        decode(taps: Self.taps(for: String(letters), in: spatial.keys))
    }

    /// 调试：查看一串字母生成的音节格。
    public func debugLattice(letters: String) -> String {
        let taps = Self.taps(for: letters, in: spatial.keys)
        let alts = taps.map { spatial.alternatives(at: $0.point, hitKey: $0.hitKey) }
        return decoder.debugLattice(alts, hits: taps.map(\.hitKey))
    }

    /// 把一串字母变成「落在键中心的点击」。找不到的字符会被跳过。
    public static func taps(for letters: String, in keys: [KeyRect]) -> [Tap] {
        var taps: [Tap] = []
        for ch in letters.lowercased() {
            guard let key = keys.first(where: { $0.label == ch }) else { continue }
            taps.append(Tap(point: CGPoint(x: key.frame.midX, y: key.frame.midY), hitKey: ch))
        }
        return taps
    }
}
