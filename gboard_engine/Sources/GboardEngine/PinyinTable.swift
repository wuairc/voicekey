import Foundation

/// 音节 token 表：GBoard 的 `pinyin_token_v_3` + `ForwardTokenDictionary` 在本引擎里的对应物。
///
/// 每个 token 是一个无声调拼音音节；词典用 token id 序列而不是字符串作为 key，
/// 这与 GBoard 主词典「token-id 编码的 marisa-trie key」结构一致。
///
/// 同时携带小鹤双拼的「音节 → 两键码」映射（由 rime 小鹤 schema 的 algebra 规则离线生成）。
public struct PinyinTable: Sendable {
    public let syllables: [String]
    /// 与 `syllables` 对齐：每个音节的全部小鹤码（多数 1 个，零声母音节可能有 2 个）。
    public let flypyCodes: [[String]]

    public init(tsv: String) throws {
        var syllables: [String] = []
        var codes: [[String]] = []
        for line in tsv.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 3, Int(parts[0]) == syllables.count else { continue }
            syllables.append(String(parts[1]))
            codes.append(parts[2].isEmpty ? [] : parts[2].split(separator: " ").map(String.init))
        }
        guard !syllables.isEmpty else {
            throw PinyinError(message: "拼音 token 表为空或格式错误")
        }
        self.syllables = syllables
        self.flypyCodes = codes
    }

    public init(url: URL) throws {
        try self.init(tsv: String(decoding: try Data(contentsOf: url), as: UTF8.self))
    }
}

public struct PinyinError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
    public var description: String { message }
}

/// 包内自带的资源。
public enum GboardEngineResources {
    /// 音节 token 表（含小鹤码），由 `tools/build_dict.py` 生成后拷入 `Resources/`。
    public static var pinyinTableURL: URL {
        Bundle.module.url(forResource: "pinyin_table", withExtension: "tsv")!
    }
}
