import UIKit

/// 按键区对外的接口：控制器的按键回调、状态刷新都走这里，不关心是哪一代按键区
protocol PadSurface: AnyObject {
    var onKey: ((KeyPad.Key) -> Void)? { get set }
    /// 九宫格左列：组字中为拼音，空闲时为标点
    var onList: ((String, _ pinyin: Bool) -> Void)? { get set }
    /// 🌐 是真按钮（系统切换输入法要 UIEvent），由控制器接上
    var wire: ((KeyButton, KeyPad.Key) -> Void)? { get set }
    /// 空格、删除的触摸阶段（长按移光标、连删、上滑清空）
    var onTrack: ((KeyButton, KeyPad.Key, UITouch.Phase, UITouch) -> Void)? { get set }
    /// 其他键按住后左右拖动移光标
    var onCursor: ((KeyButton, UITouch.Phase, UITouch) -> Void)? { get set }
    var canCursor: (() -> Bool)? { get set }
    /// 每次按下一个键：按键音、震动
    var onFeedback: (() -> Void)? { get set }
    var returnKey: KeyPad.ReturnKey { get set }
    var keys: [KeyButton] { get }
    var sideList: UIView { get }
    func set(_ s: KeyPad.Spec)
    func update(composing: Bool, pinyin: [String])
}

extension KeyPad: PadSurface {}

/// 控制器用的按键区：26 键（全拼 / 双拼、数字页、符号页）走新设计的 ModernPad，
/// 九宫格拼音仍走原来的 KeyPad（布局可在主 App 里拖动调整，原样保留）。
///
/// 26 键的数字页有两种摆法（10 键数字行 / 九宫格），由主 App「设置 › 键盘 › 数字键盘」决定，
/// 数字页上的切换键改的也是这个设置，所以两边始终一致。
final class TypingPad: UIView, PadSurface {
    private let legacy = KeyPad()
    private let modern = ModernPad()
    /// 数字页走哪一边：26 键走新按键区，九宫格拼音的 123 页仍走原按键区
    private var modernNumbers = true
    private var numGrid = false
    private var current: PadSurface {
        if spec.page == .num { return modernNumbers ? modern as PadSurface : legacy as PadSurface }
        return spec.t9 ? legacy as PadSurface : modern
    }

    var onKey: ((KeyPad.Key) -> Void)? { didSet { legacy.onKey = onKey; modern.onKey = onKey } }
    var onList: ((String, _ pinyin: Bool) -> Void)? { didSet { legacy.onList = onList; modern.onList = onList } }
    var wire: ((KeyButton, KeyPad.Key) -> Void)? { didSet { legacy.wire = wire; modern.wire = wire } }
    var onTrack: ((KeyButton, KeyPad.Key, UITouch.Phase, UITouch) -> Void)? { didSet { legacy.onTrack = onTrack; modern.onTrack = onTrack } }
    var onCursor: ((KeyButton, UITouch.Phase, UITouch) -> Void)? { didSet { legacy.onCursor = onCursor; modern.onCursor = onCursor } }
    var canCursor: (() -> Bool)? { didSet { legacy.canCursor = canCursor; modern.canCursor = canCursor } }
    var onFeedback: (() -> Void)? { didSet { legacy.onFeedback = onFeedback; modern.onFeedback = onFeedback } }
    var returnKey = KeyPad.ReturnKey() {
        didSet {
            legacy.returnKey = returnKey
            modern.returnKey = returnKey
        }
    }

    private(set) var spec = KeyPad.Spec()

    override init(frame: CGRect) {
        super.init(frame: frame)
        for v in [legacy, modern] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor),
                v.trailingAnchor.constraint(equalTo: trailingAnchor),
                v.topAnchor.constraint(equalTo: topAnchor),
                v.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        modern.isHidden = false
        legacy.isHidden = true
        modern.onNumGrid = { [weak self] in self?.saveNumGrid($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    var keys: [KeyButton] { current.keys }
    var sideList: UIView { current.sideList }

    func set(_ s: KeyPad.Spec) {
        let changed = s != spec
        spec = s
        if changed, s.page == .num {
            // 进数字页时读一次设置。控制器在九宫格拼音和「26 键 + 九宫格数字」两种情况下都发 t9，
            // 只有前者（设置里的默认布局是九宫格拼音）留在原按键区
            let p = TypingPrefs.load()
            modernNumbers = !(s.t9 && p.t9)
            numGrid = p.numGrid
        }
        modern.numGrid = numGrid
        // 两边都同步，切到哪一边都是最新状态
        legacy.set(s)
        modern.set(s)
        let onModern = current === modern
        modern.isHidden = !onModern
        legacy.isHidden = onModern
    }

    /// 在键盘上切换数字页样式：写回主 App 的同一个设置
    private func saveNumGrid(_ grid: Bool) {
        numGrid = grid
        var p = TypingPrefs.load()
        guard p.numGrid != grid else { return }
        p.numGrid = grid
        p.save()
    }

    func update(composing: Bool, pinyin: [String]) {
        legacy.update(composing: composing, pinyin: pinyin)
        modern.update(composing: composing, pinyin: pinyin)
    }
}
