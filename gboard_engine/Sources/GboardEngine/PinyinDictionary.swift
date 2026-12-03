import Foundation

/// 静态系统词典：token-id 序列 → 词条。对应 GBoard 的 `MarisaTrie` 系统词典。
///
/// 词条按 token 序列字典序排列（短前缀在前），所以每个 trie 节点都是一个连续区间，
/// 子节点用二分查找定位。整份数据是一段只读字节，不建对象树，加载后即可随机访问。
///
/// 文件布局见 `tools/build_dict.py` 的文档字符串。
public final class PinyinDictionary {
    public let entryCount: Int
    public let syllables: [String]

    private let data: Data
    private let base: UnsafeRawPointer
    private let tokenOffsetsPos: Int
    private let tokensPos: Int
    private let wordOffsetsPos: Int
    private let wordsPos: Int
    private let logWeightsPos: Int
    private let blockMaxPos: Int
    private let blockCount: Int

    private static let blockSize = 64

    public init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 12 else { throw PinyinError(message: "词典文件过短") }
        self.data = data
        // 词典是只读的：取一次裸指针供热路径直接读取，`data` 负责保活。
        self.base = data.withUnsafeBytes { $0.baseAddress! }
        let base = self.base
        func readUInt32(at offset: Int) -> UInt32 {
            base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
        }
        guard readUInt32(at: 0) == 0x314B_4247 else {   // 小端 "GBK1"
            throw PinyinError(message: "不是 gboard_engine 词典文件（magic 不匹配）: \(url.lastPathComponent)")
        }

        var pos = 4
        let syllableCount = Int(readUInt32(at: pos)); pos += 4
        var names: [String] = []
        names.reserveCapacity(syllableCount)
        for _ in 0..<syllableCount {
            let len = Int(data[data.startIndex + pos]); pos += 1
            names.append(String(decoding: UnsafeRawBufferPointer(start: base + pos, count: len), as: UTF8.self))
            pos += len
        }
        syllables = names

        entryCount = Int(readUInt32(at: pos)); pos += 4
        tokenOffsetsPos = pos
        pos += 4 * (entryCount + 1)
        let tokenCount = Int(readUInt32(at: tokenOffsetsPos + 4 * entryCount))
        tokensPos = pos
        pos += 2 * tokenCount
        wordOffsetsPos = pos
        pos += 4 * (entryCount + 1)
        let wordBytes = Int(readUInt32(at: wordOffsetsPos + 4 * entryCount))
        wordsPos = pos
        pos += wordBytes
        logWeightsPos = pos
        pos += 4 * entryCount
        blockMaxPos = pos
        blockCount = (entryCount + Self.blockSize - 1) / Self.blockSize
        guard pos + 4 * blockCount == data.count else {
            throw PinyinError(message: "词典文件长度与头部声明不一致")
        }
    }

    /// 全部词条权重的对数和 ln(Σw)。一元语言模型的概率归一化项：组句时每个词的代价是
    /// `ln(Σw) − ln(w)`，等价于 −ln P(词)。多词路径因此不会仅因为「单字都很高频」而占优。
    public private(set) lazy var logTotalWeight: Float = {
        var maxLog = -Float.infinity
        for e in 0..<entryCount { maxLog = max(maxLog, logWeight(e)) }
        var sum: Float = 0
        for e in 0..<entryCount { sum += exp(logWeight(e) - maxLog) }
        return maxLog + log(sum)
    }()

    // MARK: - 单点读取

    @inline(__always) private func readUInt32(at offset: Int) -> UInt32 {
        base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
    }

    @inline(__always) private func readUInt16(at offset: Int) -> UInt16 {
        base.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
    }

    /// 词条 `entry` 的 token 序列在 tokens 数组中的起始下标与长度。
    @inline(__always) private func tokenSpan(_ entry: Int) -> (start: Int, count: Int) {
        let s = Int(readUInt32(at: tokenOffsetsPos + 4 * entry))
        let e = Int(readUInt32(at: tokenOffsetsPos + 4 * entry + 4))
        return (s, e - s)
    }

    /// 词条 `entry` 的第 `depth` 个 token；越界返回 nil。
    @inline(__always)
    public func token(_ entry: Int, _ depth: Int) -> Int? {
        let span = tokenSpan(entry)
        guard depth < span.count else { return nil }
        return Int(readUInt16(at: tokensPos + 2 * (span.start + depth)))
    }

    public func tokenLength(_ entry: Int) -> Int {
        tokenSpan(entry).count
    }

    public func word(_ entry: Int) -> String {
        let start = Int(readUInt32(at: wordOffsetsPos + 4 * entry))
        let end = Int(readUInt32(at: wordOffsetsPos + 4 * entry + 4))
        return String(decoding: UnsafeRawBufferPointer(start: base + wordsPos + start, count: end - start), as: UTF8.self)
    }

    public func logWeight(_ entry: Int) -> Float {
        base.loadUnaligned(fromByteOffset: logWeightsPos + 4 * entry, as: Float.self)
    }

    /// 词条的拼音音节（空格分隔）。
    public func pinyin(_ entry: Int) -> String {
        var parts: [String] = []
        var depth = 0
        while let t = token(entry, depth) {
            parts.append(syllables[t])
            depth += 1
        }
        return parts.joined(separator: " ")
    }

    // MARK: - 区间导航

    /// 区间 `range` 内、token 序列长度恰好为 `depth` 的词条（它们位于区间头部）。
    public func exactRange(_ range: Range<Int>, depth: Int) -> Range<Int> {
        let lo = lowerBound(range) { tokenLength($0) > depth }
        return range.lowerBound..<lo
    }

    /// 区间 `range` 内、第 `depth` 个 token 等于 `token` 的词条。`range` 需是某个 trie 节点的完整区间。
    public func childRange(_ range: Range<Int>, depth: Int, token: Int) -> Range<Int> {
        let lo = lowerBound(range) { e in
            guard let t = self.token(e, depth) else { return false }  // 短序列排在最前
            return t >= token
        }
        guard lo < range.upperBound, self.token(lo, depth) == token else { return lo..<lo }
        let hi = lowerBound(lo..<range.upperBound) { e in
            guard let t = self.token(e, depth) else { return false }
            return t > token
        }
        return lo..<hi
    }

    /// 根区间（整本词典）。
    public var rootRange: Range<Int> { 0..<entryCount }

    private func lowerBound(_ range: Range<Int>, _ predicate: (Int) -> Bool) -> Int {
        var lo = range.lowerBound
        var hi = range.upperBound
        while lo < hi {
            let mid = (lo + hi) / 2
            if predicate(mid) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    // MARK: - 补全

    /// 区间内 ln(权重) 最大的词条（按权重降序，最多 `limit` 条）。
    ///
    /// 词条按拼音排序而不是按权重，所以用「每 64 条一块的最大值」做索引：
    /// 按块最大值从高到低扫描，块最大值低于当前第 k 名时即可停止。
    public func topEntries(in range: Range<Int>, limit: Int) -> [(entry: Int, logWeight: Float)] {
        guard limit > 0, !range.isEmpty else { return [] }
        struct Block { let index: Int; let max: Float }
        var blocks: [Block] = []
        let first = range.lowerBound / Self.blockSize
        let last = (range.upperBound - 1) / Self.blockSize
        for b in first...last {
            let m = base.loadUnaligned(fromByteOffset: blockMaxPos + 4 * b, as: Float.self)
            blocks.append(Block(index: b, max: m))
        }
        blocks.sort { $0.max > $1.max }

        var best: [(entry: Int, logWeight: Float)] = []  // 按 logWeight 升序的小顶堆（这里用有序数组）
        func push(_ e: Int, _ w: Float) {
            best.append((e, w))
            var i = best.count - 1
            while i > 0, best[i].logWeight < best[i - 1].logWeight {
                best.swapAt(i, i - 1)
                i -= 1
            }
            if best.count > limit { best.removeFirst() }
        }
        for block in blocks {
            if best.count == limit, let worst = best.first, block.max <= worst.logWeight { break }
            let lo = max(range.lowerBound, block.index * Self.blockSize)
            let hi = min(range.upperBound, (block.index + 1) * Self.blockSize)
            for e in lo..<hi {
                let w = logWeight(e)
                if best.count == limit, let worst = best.first, w <= worst.logWeight { continue }
                push(e, w)
            }
        }
        return best.reversed().map { $0 }
    }
}
