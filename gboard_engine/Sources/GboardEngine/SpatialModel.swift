import Foundation
import CoreGraphics

// MARK: - 几何

/// 键盘上的一个按键。坐标单位是「点」（iOS 的 pt），与屏幕实际尺寸一致。
public struct KeyRect: Equatable, Sendable {
    public let label: Character
    public let frame: CGRect

    public init(label: Character, frame: CGRect) {
        self.label = label
        self.frame = frame
    }
}

/// 一次物理点击：落点 + 系统判定命中的按键。
///
/// `hitKey` 就是 GBoard 里的「字面键」（`ohe.b[0]`）：输入法原本要输入的字符。
/// 纠错候选永远以它为基准计算代价，这样正常输入不会被无理由挤到后面。
public struct Tap: Equatable, Sendable {
    public let point: CGPoint
    public let hitKey: Character

    public init(point: CGPoint, hitKey: Character) {
        self.point = point
        self.hitKey = hitKey
    }
}

/// 一次点击展开出的一个候选键。`penalty` 是相对最佳键的对数似然损失（≥ 0，越小越可信）。
public struct KeyAlternative: Equatable, Sendable {
    public let key: Character
    public let penalty: Float

    public init(key: Character, penalty: Float) {
        self.key = key
        self.penalty = penalty
    }
}

// MARK: - 空间模型配置

/// GBoard `qif.java` 里硬编码的高斯参数（第一阶段逆向得到的 [观察] 数值）。
public struct SpatialConfig: Equatable, Sendable {
    /// σx² = sigmaXCoeff · (keySizeScale · 键宽mm)² + sigmaXFloor
    public var sigmaXCoeff: Float = 0.0075
    public var sigmaYCoeff: Float = 0.0108
    public var sigmaXFloor: Float = 1.68
    public var sigmaYFloor: Float = 1.33
    public var keySizeScale: Float = 1.5
    /// 邻键预筛：触摸点到键矩形的平方距离 < min(常用宽, 高)²（`SpatialModelMotionEventHandler.o()` 的紧过滤）。
    /// `qif.java` 的宽过滤是 1.44 倍，保留在此仅作参考。
    public var neighborRadius2: Float = 1.44
    /// 屏幕每英寸的点数，用于把布局换算成毫米。iPhone 主流机型约 460ppi / 3 倍缩放。
    public var pointsPerInch: Float = 153
    /// 超过这个对数似然损失的邻键直接丢弃（不可能是用户想按的键）。
    public var maxPenalty: Float = 12

    public init() {}
}

// MARK: - 空间模型

/// GBoard 的按键空间模型：每个键一个各向异性二维高斯，点击落点 → 各键的对数似然。
///
/// 公式（`02_spatial_correction.md` §3，对应 `defpackage/qhy.java:11-15` 与 `qif.java:90-96`）：
///
///     mmPerPoint = 25.4 / pointsPerInch
///     σx² = 0.0075 · (1.5 · W_mm)² + 1.68
///     σy² = 0.0108 · (1.5 · H_mm)² + 1.33
///     score = log(1 / (2π·σx·σy)) − ½ · [(x−μx)²/σx² + (y−μy)²/σy²]
public struct SpatialModel: Sendable {
    public let keys: [KeyRect]
    public let commonWidth: CGFloat
    public let commonHeight: CGFloat

    private struct Gaussian: Sendable {
        let mx: Float
        let my: Float
        let invSx2: Float
        let invSy2: Float
        let norm: Float
    }

    private let gaussians: [Gaussian]
    private let mmPerPoint: Float
    private let maxDistance2: Float
    private let maxPenalty: Float

    public init(keys: [KeyRect], config: SpatialConfig = SpatialConfig()) {
        precondition(!keys.isEmpty, "键盘布局不能为空")
        self.keys = keys
        self.maxPenalty = config.maxPenalty
        self.mmPerPoint = Float(25.4 / Double(config.pointsPerInch))

        let width = Self.modeValue(keys.map { $0.frame.width })
        let height = Self.modeValue(keys.map { $0.frame.height })
        commonWidth = width
        commonHeight = height

        let widthMM = Float(width) * mmPerPoint
        let heightMM = Float(height) * mmPerPoint
        let sx2 = config.sigmaXCoeff * pow(config.keySizeScale * widthMM, 2) + config.sigmaXFloor
        let sy2 = config.sigmaYCoeff * pow(config.keySizeScale * heightMM, 2) + config.sigmaYFloor
        let norm = log(1 / (2 * Float.pi * sqrt(sx2) * sqrt(sy2)))

        let scale = mmPerPoint
        gaussians = keys.map { key in
            Gaussian(
                mx: Float(key.frame.midX) * scale,
                my: Float(key.frame.midY) * scale,
                invSx2: 1 / sx2,
                invSy2: 1 / sy2,
                norm: norm
            )
        }
        let common = min(width, height)
        maxDistance2 = Float(common * common)
    }

    /// 把一次点击展开成带权候选键，按可信度（penalty 升序）排列。
    ///
    /// 第一名是这次点击的高斯最优键；`hitKey` 若不在其中会被追加，
    /// 这样「字面键」始终拥有一个可比较的代价。
    public func alternatives(at point: CGPoint, hitKey: Character?) -> [KeyAlternative] {
        let px = Float(point.x) * mmPerPoint
        let py = Float(point.y) * mmPerPoint

        func score(_ i: Int) -> Float {
            let g = gaussians[i]
            let ex = px - g.mx
            let ey = py - g.my
            return g.norm - 0.5 * (ex * ex * g.invSx2 + ey * ey * g.invSy2)
        }

        var scored: [(index: Int, score: Float)] = []
        var best = -Float.infinity
        for (i, key) in keys.enumerated() {
            let r = key.frame
            let dx = max(0, max(r.minX - point.x, point.x - r.maxX))
            let dy = max(0, max(r.minY - point.y, point.y - r.maxY))
            guard Float(dx * dx + dy * dy) < maxDistance2 else { continue }
            let s = score(i)
            scored.append((i, s))
            if s > best { best = s }
        }
        guard best > -Float.infinity else {
            // 落点离所有键都很远：只保留字面键
            return hitKey.map { [KeyAlternative(key: $0, penalty: 0)] } ?? []
        }

        var result: [KeyAlternative] = scored
            .filter { best - $0.score <= maxPenalty }
            .map { KeyAlternative(key: keys[$0.index].label, penalty: best - $0.score) }
            .sorted { $0.penalty < $1.penalty }

        if let hitKey, !result.contains(where: { $0.key == hitKey }),
           let i = keys.firstIndex(where: { $0.label == hitKey }) {
            let penalty = max(0, min(best - score(i), maxPenalty))
            result.append(KeyAlternative(key: hitKey, penalty: penalty))
        }
        return result
    }

    private static func modeValue(_ values: [CGFloat]) -> CGFloat {
        var counts: [CGFloat: Int] = [:]
        for v in values { counts[v, default: 0] += 1 }
        return counts.max { $0.value < $1.value }?.key ?? values[0]
    }
}

// MARK: - 布局

public enum KeyboardLayout {
    /// 标准 26 键 QWERTY（不含功能键）。尺寸是点；默认值接近 iPhone 竖屏的字母键。
    public static func qwerty(
        keyWidth: CGFloat = 32,
        keyHeight: CGFloat = 42,
        rowGap: CGFloat = 11,
        origin: CGPoint = .zero
    ) -> [KeyRect] {
        let rows: [(String, CGFloat)] = [
            ("qwertyuiop", 0),
            ("asdfghjkl", 0.5),
            ("zxcvbnm", 1.5),
        ]
        var keys: [KeyRect] = []
        for (rowIndex, row) in rows.enumerated() {
            for (col, ch) in row.0.enumerated() {
                let x = origin.x + (row.1 + CGFloat(col)) * keyWidth
                let y = origin.y + CGFloat(rowIndex) * (keyHeight + rowGap)
                keys.append(KeyRect(label: ch, frame: CGRect(x: x, y: y, width: keyWidth, height: keyHeight)))
            }
        }
        return keys
    }
}
