import Foundation
import CoreGraphics
import GboardEngine

// 命令行工具：解码演示 + 抖动点击基准。参数说明见 README。
// 所有解码都使用包内自带的音节表；词典默认取 build/rime_ice_core.bin。

// 一次性解析全部 `--选项 值`（不带值的选项记为空串）
let options: [String: String] = {
    var options: [String: String] = [:]
    let argv = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < argv.count {
        let a = argv[i]
        if a.hasPrefix("--"), i + 1 < argv.count, !argv[i + 1].hasPrefix("--") {
            options[a] = argv[i + 1]
            i += 2
        } else {
            options[a] = ""
            i += 1
        }
    }
    return options
}()
func flag(_ name: String) -> String? {
    guard let v = options[name], !v.isEmpty else { return nil }
    return v
}
func boolFlag(_ name: String) -> Bool { options[name] != nil }

let dictPath = options["--dict"] ?? ProcessInfo.processInfo.environment["GBDICT"] ?? "build/rime_ice_core.bin"
let englishPath = flag("--english") ?? "build/english.bin"
var config = EngineConfig()
if let v = flag("--mode") { config.mode = PinyinMode(rawValue: v) ?? .flypy }
if let v = flag("--sub-cost") { config.substitutionCost = Float(v) ?? config.substitutionCost }
if let v = flag("--dominance") { config.dominanceThreshold = Float(v) ?? config.dominanceThreshold }
if let v = flag("--word-penalty") { config.wordPenalty = Float(v) }
if let v = flag("--spatial-weight") { config.spatialWeight = Float(v) ?? config.spatialWeight }
if let v = flag("--abbrev-cost") { config.abbreviationCost = Float(v) ?? config.abbreviationCost }
if let v = flag("--completion-cost") { config.completionCost = Float(v) ?? config.completionCost }
if let v = flag("--prefix-penalty") { config.prefixLeftoverPenalty = Float(v) ?? config.prefixLeftoverPenalty }
if let v = flag("--abbrev-max-penalty") { config.abbreviationMaxPenalty = Float(v) ?? config.abbreviationMaxPenalty }
if let v = flag("--max-candidates") { config.maxCandidates = Int(v) ?? config.maxCandidates }
if let v = flag("--max-homophones") { config.maxHomophonesPerEdge = Int(v) ?? config.maxHomophonesPerEdge }
if let v = flag("--english-cost") { config.englishCost = Float(v) ?? config.englishCost }
if let v = flag("--english-completion-cost") { config.englishCompletionCost = Float(v) ?? config.englishCompletionCost }
if boolFlag("--no-english") { config.englishEnabled = false }
let mode = config.mode

let tableURL = GboardEngineResources.pinyinTableURL
let engine: PinyinEngine
do {
    engine = try PinyinEngine(dictionaryURL: URL(fileURLWithPath: dictPath), tableURL: tableURL,
                               englishURL: FileManager.default.fileExists(atPath: englishPath) ? URL(fileURLWithPath: englishPath) : nil,
                               config: config)
    engine.setLayout(KeyboardLayout.qwerty())
} catch {
    FileHandle.standardError.write(Data("加载失败: \(error)\n".utf8))
    exit(1)
}

func runDecode(_ keys: String) {
    let start = Date()
    let candidates = engine.decode(letters: keys)
    var ms = Date().timeIntervalSince(start) * 1000
    // 再解几次（含别的输入），看词典页进了缓存以后的速度
    for next in [keys, "yi", keys, "vuehwugq"] {
        let t = Date()
        _ = engine.decode(letters: next)
        ms = min(ms, Date().timeIntervalSince(t) * 1000)
    }
    print("输入 \(keys)（\(mode == .flypy ? "小鹤双拼" : "全拼")） → \(candidates.count) 个候选，\(String(format: "%.2f", ms)) ms")
    for (i, c) in candidates.enumerated() {
        let mark = c.isLiteral ? "字面" : "纠错×\(c.substitutions)"
        let cost = c.cost.isFinite ? String(format: "%6.2f", c.cost) : "     -"
        print(String(format: "  %2d. %-16@ %-24@ %@ %@  %@ cov=%d",
                     i + 1, c.text as NSString, c.pinyin as NSString, mark, cost, c.kind.rawValue, c.covered))
    }
}

if let keys = options["--lattice"] {
    print(engine.debugLattice(letters: keys))
    exit(0)
}
if let keys = options["--keys"] {
    runDecode(keys)
    exit(0)
}
if let keys = options["--english-keys"] {
    // 只出英文候选（键盘英文状态的路径）
    let cands = engine.decodeEnglish(keys.map { TypedKey($0) })
    print("英文 \(keys) → \(cands.map { "\($0.text)[\($0.kind.rawValue)\($0.substitutions)] \(String(format: "%.2f", $0.cost))" }.joined(separator: "  "))")
    exit(0)
}

// MARK: - 基准：模拟抖动点击，统计目标词的名次

/// 确定性正态随机数（Box–Muller + 线性同余）
struct Gaussian {
    var state: UInt64
    mutating func next() -> Float {
        var u1: Float, u2: Float
        repeat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            u1 = Float(state >> 40) / Float(1 << 24)
            state = state &* 6364136223846793005 &+ 1442695040888963407
            u2 = Float(state >> 40) / Float(1 << 24)
        } while u1 <= 0
        return sqrt(-2 * log(u1)) * cos(2 * Float.pi * u2)
    }
}

func runBench(trials: Int, sigmaMM: Float, wordLimit: Int, wordOffset: Int) {
    let keys = engine.layout
    let mmPerPoint = 25.4 / CGFloat(config.spatial.pointsPerInch)
    let dict = engine.dictionary
    // 测试词：恰好 2 个音节、2 个汉字、权重最高的若干词
    var pool: [(text: String, tokens: [Int], logW: Float)] = []
    for entry in 0..<dict.entryCount {
        guard dict.tokenLength(entry) == 2 else { continue }
        let text = dict.word(entry)
        guard text.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }), text.count == 2 else { continue }
        let want = wordLimit + wordOffset
        if pool.count < want {
            pool.append((text, (0..<2).map { dict.token(entry, $0)! }, dict.logWeight(entry)))
            if pool.count == want { pool.sort { $0.logW > $1.logW } }
        } else if dict.logWeight(entry) > pool.last!.logW {
            pool[pool.count - 1] = (text, (0..<2).map { dict.token(entry, $0)! }, dict.logWeight(entry))
            var i = pool.count - 1
            while i > 0, pool[i].logW > pool[i - 1].logW { pool.swapAt(i, i - 1); i -= 1 }
        }
    }
    if wordOffset > 0 { pool.removeFirst(min(wordOffset, pool.count)) }
    let table = try! PinyinTable(url: tableURL)
    var total = 0, top1 = 0, top3 = 0, literalTop1 = 0, overCorrected = 0
    var worst: [(String, Int)] = []
    var rng = Gaussian(state: 20261203)
    let start = Date()
    for word in pool {
        // 目标按键串：小鹤取每个音节的码，全拼取音节本身
        var letters = ""
        for t in word.tokens {
            if mode == .flypy {
                letters += table.flypyCodes[t].first ?? table.syllables[t]
            } else {
                letters += table.syllables[t]
            }
        }
        let intended = PinyinEngine.taps(for: letters, in: keys)
        guard intended.count == letters.count else { continue }
        for _ in 0..<trials {
            var taps: [Tap] = []
            for tap in intended {
                let dx = CGFloat(rng.next() * sigmaMM) / mmPerPoint
                let dy = CGFloat(rng.next() * sigmaMM) / mmPerPoint
                let p = CGPoint(x: tap.point.x + dx, y: tap.point.y + dy)
                // 系统命中判定：落点所在的键；落在间隙时取最近的键
                var hit = tap.hitKey
                if keys.first(where: { $0.frame.contains(p) })?.label == nil {
                    var bestD = CGFloat.infinity
                    for k in keys {
                        let dxx = k.frame.midX - p.x, dyy = k.frame.midY - p.y
                        let d = (dxx * dxx + dyy * dyy).squareRoot()
                        if d < bestD { bestD = d; hit = k.label }
                    }
                } else {
                    hit = keys.first(where: { $0.frame.contains(p) })!.label
                }
                taps.append(Tap(point: p, hitKey: hit))
            }
            let candidates = engine.decode(taps: taps)
            total += 1
            if sigmaMM == 0, candidates.first?.isLiteral == true { literalTop1 += 1 }
            // 过度纠错：首屏是一个「纠错得到的、且不是目标词」的候选，而字面候选里明明有目标词
            if let first = candidates.first, first.substitutions > 0, first.text != word.text,
               candidates.contains(where: { $0.isLiteral && $0.text == word.text }) {
                overCorrected += 1
            }
            if let rank = candidates.firstIndex(where: { $0.text == word.text }) {
                if rank == 0 { top1 += 1 } else if rank < 3 { top3 += 1 }
                worst.append((word.text, rank + 1))
            } else {
                worst.append((word.text, 99))
            }
        }
    }
    let ms = Date().timeIntervalSince(start) * 1000
    print("模式 \(mode.rawValue)  σ=\(sigmaMM)mm  词 \(pool.count) 个 × \(trials) 次 = \(total) 次解码，平均 \(String(format: "%.2f", Float(ms) / Float(total))) ms/次")
    print(String(format: "  目标词 Top1: %.1f%%   Top3: %.1f%%", Float(top1) / Float(total) * 100, Float(top1 + top3) / Float(total) * 100))
    if sigmaMM == 0 {
        print(String(format: "  零误差时字面候选 Top1（零倒挂）: %.1f%%", Float(literalTop1) / Float(total) * 100))
    }
    print(String(format: "  过度纠错率（首屏是别的纠错词、字面候选却有目标词）: %.2f%%", Float(overCorrected) / Float(total) * 100))
    let misses = worst.filter { $0.1 > 3 }
    print("  未进 Top3 的词（前 15 个）: \(misses.prefix(15).map { "\($0.0)#\($0.1)" }.joined(separator: " "))")
}

if boolFlag("--bench") {
    let trials = Int(flag("--trials") ?? "10") ?? 10
    let sigma = Float(flag("--sigma") ?? "1.0") ?? 1.0
    let limit = Int(flag("--words") ?? "300") ?? 300
    runBench(trials: trials, sigmaMM: sigma, wordLimit: limit, wordOffset: Int(flag("--word-offset") ?? "0") ?? 0)
    exit(0)
}

print("""
用法:
  gboard-cli --keys <字母串> [--mode flypy|quanpin]        解码并打印候选
  gboard-cli --bench [--sigma 毫米] [--trials N] [--words N]  抖动点击基准
  可选: --dict <词典.bin> --sub-cost X --dominance X --word-penalty X --spatial-weight X
        --abbrev-cost X --completion-cost X --prefix-penalty X
""")

