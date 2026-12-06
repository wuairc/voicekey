import Foundation

/// 英文词频词典：小写单词 → ln(词频)。按字母排序，所以同一个前缀的词是一段连续区间。
///
/// 文件布局见 `tools/build_english.py`。整份数据是一段只读字节，加载后随机访问。
public final class EnglishDictionary {
    public let count: Int

    private let data: Data
    private let base: UnsafeRawPointer
    private let offsetsPos: Int
    private let wordsPos: Int
    private let weightsPos: Int

    public init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 12 else { throw PinyinError(message: "英文词典文件过短") }
        self.data = data
        self.base = data.withUnsafeBytes { $0.baseAddress! }
        let base = self.base
        func u32(_ offset: Int) -> UInt32 { base.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
        guard u32(0) == 0x3157_4E45 else {   // 小端 "ENW1"
            throw PinyinError(message: "不是 gboard_engine 英文词典文件（magic 不匹配）: \(url.lastPathComponent)")
        }
        count = Int(u32(4))
        offsetsPos = 8
        wordsPos = offsetsPos + 4 * (count + 1)
        weightsPos = wordsPos + Int(u32(offsetsPos + 4 * count))
        guard weightsPos + 4 * count == data.count else {
            throw PinyinError(message: "英文词典文件长度与头部声明不一致")
        }
    }

    /// 全部词频的对数和 ln(Σf)。英文词的权重要用它换算到中文词典的量纲上（见 `EnglishDecoder`）。
    public private(set) lazy var logTotalWeight: Float = {
        var maxLog = -Float.infinity
        for e in 0..<count { maxLog = max(maxLog, logWeight(e)) }
        var sum: Float = 0
        for e in 0..<count { sum += exp(logWeight(e) - maxLog) }
        return maxLog + log(sum)
    }()

    @inline(__always) private func offset(_ i: Int) -> Int {
        Int(base.loadUnaligned(fromByteOffset: offsetsPos + 4 * i, as: UInt32.self))
    }

    public var entryRange: Range<Int> { 0..<count }

    public func word(_ entry: Int) -> String {
        let start = offset(entry), end = offset(entry + 1)
        return String(decoding: UnsafeRawBufferPointer(start: base + wordsPos + start, count: end - start), as: UTF8.self)
    }

    public func logWeight(_ entry: Int) -> Float {
        base.loadUnaligned(fromByteOffset: weightsPos + 4 * entry, as: Float.self)
    }

    /// `s` 与第 `entry` 个词按字母序比较：小于返回负数，相等 0，大于正数
    private func compare(_ s: [UInt8], _ entry: Int) -> Int {
        let start = offset(entry), len = offset(entry + 1) - start
        let n = min(len, s.count)
        for k in 0..<n {
            let c = base.load(fromByteOffset: wordsPos + start + k, as: UInt8.self)
            if c != s[k] { return Int(c) - Int(s[k]) }
        }
        return len - s.count
    }

    private func lowerBound(_ s: [UInt8]) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if compare(s, mid) < 0 { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// 以 `s` 开头的词的区间
    public func prefixRange(_ s: [UInt8]) -> Range<Int> {
        let lo = lowerBound(s)
        var end = s
        while let last = end.last {
            if last < 0x7A {   // 'z'
                end[end.count - 1] = last + 1
                return lo..<lowerBound(end)
            }
            end.removeLast()
        }
        return lo..<count
    }

    public func lookup(_ s: [UInt8]) -> Int? {
        let i = lowerBound(s)
        guard i < count, compare(s, i) == 0 else { return nil }
        return i
    }

    /// 区间内词频最高的词（按词频降序，最多 `limit` 个）
    public func topEntries(in range: Range<Int>, limit: Int) -> [(entry: Int, logWeight: Float)] {
        guard limit > 0, !range.isEmpty else { return [] }
        var best: [(entry: Int, logWeight: Float)] = []   // 按权重升序，第 0 个是当前最差的
        for e in range {
            let w = logWeight(e)
            if best.count == limit, w <= best[0].logWeight { continue }
            best.append((e, w))
            var i = best.count - 1
            while i > 0, best[i].logWeight < best[i - 1].logWeight {
                best.swapAt(i, i - 1)
                i -= 1
            }
            if best.count > limit { best.removeFirst() }
        }
        return best.reversed()
    }
}
