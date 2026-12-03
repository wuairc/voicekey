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
    private var spatial: SpatialModel
    private var decoder: Decoder
    private let table: PinyinTable

    /// - Parameters:
    ///   - dictionaryURL: `tools/build_dict.py` 生成的 `.bin`
    ///   - tableURL: 同一次构建生成的 `pinyin_table.tsv`
    public convenience init(dictionaryURL: URL, tableURL: URL, config: EngineConfig = EngineConfig()) throws {
        let dictionary = try PinyinDictionary(url: dictionaryURL)
        let table = try PinyinTable(url: tableURL)
        self.init(dictionary: dictionary, table: table, config: config)
    }

    public init(dictionary: PinyinDictionary, table: PinyinTable, config: EngineConfig = EngineConfig()) {
        self.config = config
        self.dictionary = dictionary
        self.table = table
        self.spatial = SpatialModel(keys: KeyboardLayout.qwerty(), config: config.spatial)
        self.decoder = Decoder(dictionary: dictionary, table: table, config: config)
    }

    /// 更新配置。模式与空间参数变化时重建解码器与空间模型。
    public func updateConfig(_ newConfig: EngineConfig) {
        let rebuildDecoder = newConfig != config
        let rebuildSpatial = newConfig.spatial != config.spatial
        let keys = spatial.keys
        config = newConfig
        if rebuildSpatial { spatial = SpatialModel(keys: keys, config: newConfig.spatial) }
        if rebuildDecoder { decoder = Decoder(dictionary: dictionary, table: table, config: newConfig) }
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
