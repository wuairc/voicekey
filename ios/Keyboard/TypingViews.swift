import UIKit
import UIKit.UIGestureRecognizerSubclass

/// 打字按键区的键位定义：26 键（字母、数字、符号页），尺寸对照 iOS 26 系统拼音键盘（440pt 宽机型实测）
enum KeyPad {
    enum Page { case abc, num, sym }

    enum Key: Equatable {
        case letter(Character), text(String)
        /// enter：随输入框变成 换行 / 发送 / 搜索 的回车
        case space, back, enter, globe, shift, lang, page(Page)
    }

    /// Shift 三态：关 / 下一个字母大写 / 一直大写
    enum Shift: Equatable {
        case off, once, locked
        var active: Bool { self != .off }
    }

    struct Spec: Equatable {
        var zh = true
        var page = Page.abc
        var shift = Shift.off
        /// 系统没在键盘下方提供 🌐 时（Home 键机型等）才在键盘里放
        var globe = true
    }

    /// 回车键随输入框的 returnKeyType 变（搜索、发送……）
    struct ReturnKey: Equatable {
        var title = "换行"
        /// 非默认动作用强调色（同系统）
        var accent = false
        /// enablesReturnKeyAutomatically 且输入框为空时置灰、不响应
        var enabled = true

        init(title: String = "换行", accent: Bool = false, enabled: Bool = true) {
            self.title = title
            self.accent = accent
            self.enabled = enabled
        }

        init(type: UIReturnKeyType, enabled: Bool) {
            let title: String
            switch type {
            case .default: title = "换行"
            case .go: title = "前往"
            case .google, .yahoo, .search: title = "搜索"
            case .join: title = "加入"
            case .next: title = "下一项"
            case .route: title = "路线"
            case .send: title = "发送"
            case .done: title = "完成"
            case .emergencyCall: title = "紧急呼叫"
            case .continue: title = "继续"
            @unknown default: title = "换行"
            }
            self.init(title: title, accent: enabled && type != .default && type != .next, enabled: enabled)
        }
    }

    /// 系统键盘的键圆角
    static let radius: CGFloat = 8.5
}

/// 系统键盘式的按键放大气泡：上方放大字，下方连着按下的键
final class KeyPopup: UIView {
    private let shape = CAShapeLayer()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        layer.zPosition = 10
        shape.shadowColor = UIColor.black.cgColor
        shape.shadowOpacity = 0.3
        shape.shadowRadius = 1.5
        shape.shadowOffset = CGSize(width: 0, height: 0.5)
        layer.addSublayer(shape)
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 34)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, over k: CGRect, in area: CGRect) {
        let bw = k.width + 22, bh = (k.height * 1.15).rounded()
        let x = min(max(k.midX - bw / 2, area.minX), area.maxX - bw)
        let y = k.minY - bh + 2
        frame = CGRect(x: x, y: y, width: bw, height: k.maxY - y)
        let stem = CGRect(x: k.minX - x, y: bh - 14, width: k.width, height: frame.height - bh + 14)
        let path = UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: bw, height: bh), cornerRadius: 11)
        path.append(UIBezierPath(roundedRect: stem, cornerRadius: KeyPad.radius))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.path = path.cgPath
        shape.shadowPath = path.cgPath
        shape.fillColor = Theme.key.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
        label.text = text
        label.textColor = Theme.fg
        label.frame = CGRect(x: 0, y: 0, width: bw, height: bh - 6)
        isHidden = false
    }
}

/// 只观察不拦截的触摸跟踪：手势识别器不受屏幕边缘系统手势的延迟，按键区左右两边的键也即按即响
private final class TouchTracker: UIGestureRecognizer {
    var onBegan: ((UITouch) -> Void)?
    var onMoved: ((UITouch) -> Void)?
    var onEnded: ((UITouch, _ cancelled: Bool) -> Void)?
    private var live = Set<ObjectIdentifier>()

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for t in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            live.insert(ObjectIdentifier(t))
            onBegan?(t)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        touches.forEach { onMoved?($0) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { end(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { end(touches, cancelled: true) }

    private func end(_ touches: Set<UITouch>, cancelled: Bool) {
        for t in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            live.remove(ObjectIdentifier(t))
            onEnded?(t, cancelled)
        }
        // 所有手指都抬起才收尾，多指交替时一直在跟踪
        if live.isEmpty { state = .failed }
    }

    override func reset() { live.removeAll() }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// 组字时替换顶部工具栏：上行拼音预览，下行候选（按钮复用），右侧展开
final class CompBar: UIView {
    var onPick: ((Int) -> Void)?
    var onMore: (() -> Void)?
    let preedit = UILabel()
    private let scroll = UIScrollView()
    private let more = UIButton(type: .system)
    private let divider = UIView()
    private var pool: [UIButton] = []
    private var count = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        preedit.font = .systemFont(ofSize: 12.5)
        preedit.lineBreakMode = .byTruncatingHead
        preedit.accessibilityIdentifier = "preedit"
        scroll.showsHorizontalScrollIndicator = false
        scroll.hideEdgeEffects()
        more.tintColor = Theme.fg2
        more.addAction(UIAction { [weak self] _ in self?.onMore?() }, for: .touchUpInside)
        divider.backgroundColor = Theme.line
        [preedit, scroll, more, divider].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(confirmed: String, picked: [String], guess: [String], candidates: [String], expanded: Bool) {
        let t = NSMutableAttributedString(string: confirmed, attributes: [.foregroundColor: Theme.fg, .font: UIFont.systemFont(ofSize: 12.5, weight: .medium)])
        let plain: [NSAttributedString.Key: Any] = [.foregroundColor: Theme.fg2, .font: UIFont.systemFont(ofSize: 12.5)]
        if !picked.isEmpty {
            t.append(NSAttributedString(string: picked.joined(separator: "'"), attributes: [.foregroundColor: Theme.accent, .font: UIFont.systemFont(ofSize: 12.5)]))
            if !guess.isEmpty { t.append(NSAttributedString(string: "'", attributes: plain)) }
        }
        t.append(NSAttributedString(string: guess.joined(separator: "'"), attributes: plain))
        preedit.attributedText = t
        preedit.accessibilityLabel = t.string

        more.setImage(Theme.symbol(expanded ? "chevron.up" : "chevron.down", 14), for: .normal)
        more.accessibilityLabel = expanded ? "收起候选" : "更多候选"
        scroll.isHidden = expanded
        count = candidates.count
        while pool.count < count {
            let b = UIButton(type: .custom)
            let i = pool.count
            b.accessibilityIdentifier = "cand\(i)"
            b.setBackgroundImage(UIImage.pixel(Theme.key2), for: .highlighted)
            b.layer.cornerRadius = 6
            b.clipsToBounds = true
            b.addAction(UIAction { [weak self] _ in self?.onPick?(i) }, for: .touchUpInside)
            pool.append(b)
            scroll.addSubview(b)
        }
        var x: CGFloat = 0
        for (i, b) in pool.enumerated() {
            b.isHidden = i >= count
            guard i < count else { continue }
            let font = UIFont.systemFont(ofSize: 18, weight: i == 0 ? .semibold : .regular)
            b.setAttributedTitle(NSAttributedString(string: candidates[i], attributes: [.font: font, .foregroundColor: i == 0 ? Theme.accent : Theme.fg]), for: .normal)
            b.accessibilityLabel = candidates[i]
            let w = ceil((candidates[i] as NSString).size(withAttributes: [.font: font]).width) + 18
            b.frame = CGRect(x: x, y: 0, width: w, height: 28)
            x += w + 2
        }
        scroll.contentSize = CGSize(width: x, height: 28)
        scroll.contentOffset = .zero
    }

    /// 展开键的宽度和整条栏一样高（44pt），比箭头图标大一圈，手指不用对准
    private static let moreWidth: CGFloat = 44

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        preedit.frame = CGRect(x: 10, y: 2, width: w - 10 - Self.moreWidth, height: 16)
        scroll.frame = CGRect(x: 2, y: 16, width: w - 2 - Self.moreWidth, height: 28)
        more.frame = CGRect(x: w - Self.moreWidth, y: 0, width: Self.moreWidth, height: bounds.height)
        divider.frame = CGRect(x: w - Self.moreWidth, y: 5, width: 0.5, height: bounds.height - 10)
    }

    /// 箭头上下各再放宽 10pt；落在空白处（不是候选上）的也算点到展开键
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit === self, more.frame.insetBy(dx: 0, dy: -10).contains(point) { return more }
        return hit
    }
}

/// 展开的候选：四列网格（单元复用、滚到底再取下一批），右侧收起 / 重输 / ⌫
final class CandidateGrid: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    var source: ((_ from: Int, _ limit: Int) -> [String])?
    var onPick: ((Int) -> Void)?
    var onCollapse: (() -> Void)?
    var onRetype: (() -> Void)?
    let back = KeyButton(symbol: "delete.left", style: .fn)
    private let grid: UICollectionView
    private var items: [String] = []
    private var exhausted = false
    private let batch = 60
    private let side = UIStackView()

    override init(frame: CGRect) {
        let flow = UICollectionViewFlowLayout()
        flow.minimumLineSpacing = 0
        flow.minimumInteritemSpacing = 0
        grid = UICollectionView(frame: .zero, collectionViewLayout: flow)
        super.init(frame: frame)
        grid.backgroundColor = Theme.key
        grid.hideEdgeEffects()
        grid.layer.cornerRadius = 8
        grid.dataSource = self
        grid.delegate = self
        grid.register(Cell.self, forCellWithReuseIdentifier: "c")
        grid.accessibilityIdentifier = "cand-grid"
        let collapse = KeyButton("收起", style: .fn)
        collapse.fontSize = 14
        collapse.addAction(UIAction { [weak self] _ in self?.onCollapse?() }, for: .touchUpInside)
        let retype = KeyButton("重输", style: .fn)
        retype.fontSize = 14
        retype.addAction(UIAction { [weak self] _ in self?.onRetype?() }, for: .touchUpInside)
        back.accessibilityLabel = "删除"
        side.addArrangedSubview(collapse)
        side.addArrangedSubview(retype)
        side.addArrangedSubview(back)
        side.axis = .vertical
        side.spacing = 6
        side.distribution = .fillEqually
        addSubview(grid)
        addSubview(side)
    }

    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        items = source?(0, batch) ?? []
        exhausted = items.count < batch
        grid.reloadData()
        grid.contentOffset = .zero
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let r = bounds.inset(by: UIEdgeInsets(top: 4, left: 4, bottom: 6, right: 4))
        grid.frame = CGRect(x: r.minX, y: r.minY, width: r.width - 64, height: r.height)
        side.frame = CGRect(x: r.maxX - 58, y: r.minY, width: 58, height: r.height)
        grid.collectionViewLayout.invalidateLayout()
    }

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
        let c = cv.dequeueReusableCell(withReuseIdentifier: "c", for: ip) as! Cell
        c.set(items[ip.item], first: ip.item == 0)
        if !exhausted, ip.item >= items.count - 12 {
            let more = source?(items.count, batch) ?? []
            exhausted = more.count < batch
            if !more.isEmpty {
                let start = items.count
                items += more
                DispatchQueue.main.async { cv.insertItems(at: (start..<start + more.count).map { IndexPath(item: $0, section: 0) }) }
            }
        }
        return c
    }

    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt ip: IndexPath) -> CGSize {
        let col = floor(cv.bounds.width / 4)
        let w = (items[ip.item] as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 18)]).width + 16
        return CGSize(width: col * min(4, ceil(w / col)), height: 44)
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt ip: IndexPath) { onPick?(ip.item) }

    private final class Cell: UICollectionViewCell {
        private let label = UILabel()
        private let right = UIView()
        private let bottom = UIView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            label.textAlignment = .center
            label.lineBreakMode = .byTruncatingMiddle
            right.backgroundColor = Theme.line
            bottom.backgroundColor = Theme.line
            [label, right, bottom].forEach(contentView.addSubview)
            selectedBackgroundView = UIView()
            selectedBackgroundView?.backgroundColor = Theme.key2
            isAccessibilityElement = true
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { fatalError() }

        func set(_ text: String, first: Bool) {
            label.text = text
            label.font = .systemFont(ofSize: 18, weight: first ? .semibold : .regular)
            label.textColor = first ? Theme.accent : Theme.fg
            accessibilityLabel = text
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let b = contentView.bounds
            label.frame = b.insetBy(dx: 4, dy: 0)
            right.frame = CGRect(x: b.width - 0.5, y: 0, width: 0.5, height: b.height)
            bottom.frame = CGRect(x: 0, y: b.height - 0.5, width: b.width, height: 0.5)
        }
    }
}

extension UIImage {
    /// 1×1 纯色图，用作按钮按下底色（动态颜色在绘制时解析）
    static func pixel(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
    }
}

extension UIScrollView {
    /// iOS 26 起滚动视图默认在边缘加柔化模糊；键盘里的候选行、拼音列都很矮，字会被整片糊掉
    func hideEdgeEffects() {
        guard #available(iOS 26.0, *) else { return }
        for edge in [topEdgeEffect, bottomEdgeEffect, leftEdgeEffect, rightEdgeEffect] { edge.isHidden = true }
    }
}
