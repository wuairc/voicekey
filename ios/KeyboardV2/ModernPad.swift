import UIKit
import UIKit.UIGestureRecognizerSubclass

/// 重新设计的按键区：26 键（全拼 / 双拼）、数字页、符号页。
///
/// 数字页有两种摆法，页上有切换键：10 键数字行，或九宫格（3×3 大数字键，两侧放常用符号）。
///
/// 标点的摆法：
/// - 主页面底行直接放「，」「。」（英文为 `,` `.`）；
/// - 首行字母长按出数字（q–p 对应 1–0，同系统键盘）；
/// - 「，」「。」长按弹出一条常用符号，按使用频率从左到右排，手指滑上去松手即输入；
///   松手时还停在原键上则照常输入「，」「。」；
/// - 数字页第 2、3 行和符号页的行内顺序同样按频率排（见 Symbols.swift）。
///
/// 数字页的摆法由主 App「设置 › 键盘 › 数字键盘」决定，页上的切换键改的也是这个设置。
final class ModernPad: UIView {
    private enum Width { case unit, sys, enter, flex }

    private struct Item {
        let key: KeyPad.Key
        let button: KeyButton
        var width = Width.unit
        /// 长按后弹出供滑选的符号（按频率排）；为空表示这个键长按是别的用途
        var strip: [String] = []
        /// 手指点按时直接执行的动作（数字页的样式切换键用）；为 nil 时按 `key` 报给外面
        var action: (() -> Void)?
        /// 按住到时长后执行的动作（Shift 锁定）；触发后松手不再算一次点按
        var hold: (() -> Void)?
    }

    /// 系统键盘的键圆角
    static let radius: CGFloat = KeyPad.radius

    /// 按下一个键（松手时）。旁白、测试直接激活按钮时走这里，没有落点
    var onKey: ((KeyPad.Key) -> Void)?
    /// 手指按下后松开的键和落点（按键区坐标）。字母键的落点交给拼音引擎算邻键纠错
    var onTap: ((KeyPad.Key, CGPoint) -> Void)?
    var wire: ((KeyButton, KeyPad.Key) -> Void)?
    var onTrack: ((KeyButton, KeyPad.Key, UITouch.Phase, UITouch) -> Void)?
    var onCursor: ((KeyButton, UITouch.Phase, UITouch) -> Void)?
    var canCursor: (() -> Bool)?
    var onFeedback: (() -> Void)?
    /// Shift 按住够久：通知外面切换「锁定大写」
    var onShiftHold: (() -> Void)?

    private(set) var spec = KeyPad.Spec()
    private var built: KeyPad.Spec?
    private var rows: [[Item]] = []
    private var space: KeyButton?
    private var enter: KeyButton?
    private var composing = false
    /// 最近一次布局的字母键宽，长按条的格子同宽
    private var unitWidth: CGFloat = 36
    var returnKey = KeyPad.ReturnKey() { didSet { if returnKey != oldValue { applyReturn() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // 键盘扩展里完全透明的点收不到触摸，键缝要能按就得有一点底色
        backgroundColor = UIColor.black.withAlphaComponent(0.001)
        isMultipleTouchEnabled = true
        let tracker = PadTouchTracker()
        tracker.onBegan = { [weak self] in self?.began($0) }
        tracker.onMoved = { [weak self] in self?.moved($0) }
        tracker.onEnded = { [weak self] in self?.ended($0, cancelled: $1) }
        addGestureRecognizer(tracker)
        addSubview(popup)
        addSubview(strip)
    }

    required init?(coder: NSCoder) { fatalError() }

    var keys: [KeyButton] { rows.flatMap { $0.map(\.button) } }
    /// 字母键的位置（按键区坐标），拼音引擎用它和落点判断按到了哪个键的附近
    var letterFrames: [(label: Character, frame: CGRect)] {
        rows.joined().compactMap {
            if case .letter(let c) = $0.key { return (c, $0.button.frame) }
            return nil
        }
    }

    func set(_ s: KeyPad.Spec) {
        // 进数字页时读一次设置；之后在键盘上切换的结果等下次进数字页再读
        if s.page == .num, s != built { numGrid = TypingPrefs.load().numGrid }
        spec = s
        guard built != s else { return }
        built = s
        cancelAll()
        rebuild()
    }

    /// 数字页用九宫格还是 10 键数字行（`TypingPrefs.numGrid`）
    var numGrid = false {
        didSet {
            guard numGrid != oldValue, built == spec, spec.page == .num else { return }
            cancelAll()
            rebuild()
        }
    }
    /// 切换数字页样式后保存，默认写回主 App 的同一个设置
    var persistNumGrid: (Bool) -> Void = { grid in
        var p = TypingPrefs.load()
        guard p.numGrid != grid else { return }
        p.numGrid = grid
        p.save()
    }

    private func rebuild() {
        rows.flatMap { $0 }.forEach { $0.button.removeFromSuperview() }
        space = nil
        enter = nil
        grid = spec.page == .num && numGrid
        rows = build(spec)
        for it in rows.joined() {
            it.button.isUserInteractionEnabled = it.key == .globe
            addSubview(it.button)
        }
        bringSubviewToFront(popup)
        bringSubviewToFront(strip)
        applyReturn()
        setNeedsLayout()
    }

    /// 当前键位是不是九宫格数字页（只影响摆法）
    private(set) var grid = false

    /// 每次按键后刷新会变的部分
    func update(composing: Bool) {
        self.composing = composing
        space?.setTitle(composing ? "首选词" : "空格", for: .normal)
        space?.accessibilityHint = composing ? "选择首选词" : "长按移动光标"
        applyReturn()
    }

    private func applyReturn() {
        guard let enter else { return }
        let r = composing ? KeyPad.ReturnKey(title: "确认") : returnKey
        enter.setTitle(r.title, for: .normal)
        enter.style = r.accent ? .enter : .key
        enter.muted = !r.enabled
        enter.accessibilityLabel = r.title
    }

    // MARK: 键位

    private func make(_ key: KeyPad.Key, _ width: Width = .unit, strip: [String] = []) -> Item {
        let b: KeyButton
        switch key {
        case .letter(let c):
            let t = spec.shift.active ? c.uppercased() : String(c)
            b = KeyButton(t, style: .key)
            b.fontSize = 23
            b.accessibilityLabel = String(c)
        case .text(let s):
            b = KeyButton(s, style: .key)
            b.fontSize = s.count == 1 && s.first!.isNumber ? 23 : 20
            b.accessibilityLabel = s
        case .space:
            b = KeyButton("空格", style: .key)
            b.fontSize = 16
            b.accessibilityLabel = "空格"
            b.accessibilityIdentifier = "空格"
            space = b
        case .back:
            b = KeyButton(symbol: "delete.left", style: .key)
            b.accessibilityLabel = "删除"
        case .enter:
            b = KeyButton("换行", style: .key)
            b.fontSize = 16
            b.accessibilityLabel = "换行"
            b.accessibilityIdentifier = "换行"
            enter = b
        case .globe:
            b = KeyButton(symbol: "globe", style: .key)
            b.accessibilityLabel = "切换输入法"
        case .shift:
            let symbol = switch spec.shift {
            case .off: "shift"
            case .once: "shift.fill"
            case .locked: "capslock.fill"
            }
            b = KeyButton(symbol: symbol, style: .key)
            b.accessibilityLabel = "大写"
            b.accessibilityValue = switch spec.shift {
            case .off: "关闭"
            case .once: "下一个字母大写"
            case .locked: "已锁定"
            }
            b.accessibilityHint = "单击大写一个字母，长按锁定大写"
        case .lang:
            b = KeyButton(nil, style: .key)
            let on = UIFont.systemFont(ofSize: 16), off = UIFont.systemFont(ofSize: 12)
            let t = NSMutableAttributedString()
            t.append(NSAttributedString(string: spec.zh ? "中" : "中/", attributes: [.font: spec.zh ? on : off, .foregroundColor: spec.zh ? Theme.fg : Theme.fg3]))
            t.append(NSAttributedString(string: spec.zh ? "/英" : "英", attributes: [.font: spec.zh ? off : on, .foregroundColor: spec.zh ? Theme.fg3 : Theme.fg]))
            b.setAttributedTitle(t, for: .normal)
            b.accessibilityLabel = "中英切换"
            b.accessibilityValue = spec.zh ? "中文" : "英文"
        case .page(let p):
            // 键上写的是它要打开的页：123 / ABC / #+=（同系统键盘）
            let title = switch p {
            case .num: "123"
            case .abc: "ABC"
            case .sym: "#+="
            }
            b = KeyButton(title, style: .key)
            b.fontSize = 16
            b.accessibilityLabel = title
        }
        // iOS 26 系统键盘：功能键与字母键同为白底、大圆角
        b.layer.cornerRadius = Self.radius
        if let first = strip.first {
            // 右上角小字提示长按出的第一个符号
            b.hint = first
            b.hintCorner = true
            b.accessibilityHint = "长按显示更多符号"
        }
        if key == .globe { wire?(b, key) } else { b.activate = { [weak self] in self?.onKey?(key) } }
        var item = Item(key: key, button: b, width: width, strip: strip)
        if key == .shift {
            item.hold = { [weak self] in self?.onShiftHold?() }
            b.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "锁定大写") { [weak self] _ in
                self?.onShiftHold?()
                return true
            }]
        }
        return item
    }

    private func build(_ s: KeyPad.Spec) -> [[Item]] {
        let zh = s.zh
        func letters(_ x: String, digits: Bool = false) -> [Item] {
            x.map { c in
                let d = digits ? Symbols.topRowDigits.first { $0.0 == String(c) }?.1 : nil
                return make(.letter(c), strip: d.map { [$0] } ?? [])
            }
        }
        func texts(_ a: [String]) -> [Item] { a.map { make(.text($0)) } }
        let r: [[Item]]
        switch s.page {
        case .abc:
            // 第三行左端统一是 Shift：单击大写一个字母，长按锁定
            let lead = make(.shift, .sys)
            r = [letters("qwertyuiop", digits: true), letters("asdfghjkl"), [lead] + letters("zxcvbnm") + [make(.back, .sys)]]
        case .num where grid:
            let g = Symbols.gridPage(zh: zh)
            r = [[make(.text(g.minus), strip: g.minusStrip)] + texts((1...3).map(String.init)) + [make(.back)],
                 [make(.text(g.slash), strip: g.slashStrip)] + texts((4...6).map(String.init))
                     + [make(.text(g.period), strip: Symbols.periodStrip(zh: zh))],
                 [make(.page(.sym), .sys)] + texts((7...9).map(String.init)) + [make(.text(g.comma), strip: Symbols.commaStrip(zh: zh))]]
        case .num:
            let p = Symbols.numberPage(zh: zh)
            r = [texts((1...9).map(String.init) + ["0"]), texts(p.row), [make(.page(.sym), .sys)] + texts(p.punct) + [make(.back, .sys)]]
        case .sym:
            let p = Symbols.symbolPage(zh: zh)
            r = [texts(p.row1), texts(p.row2), [make(.page(.num), .sys)] + texts(p.punct) + [make(.back, .sys)]]
        }
        var bottom: [Item] = [make(.page(s.page == .abc ? .num : .abc), .sys)]
        if s.globe { bottom.append(make(.globe)) }
        if s.page == .num { bottom.append(gridToggle()) }
        if s.page == .abc {
            bottom += [make(.lang, .sys),
                       make(.text(zh ? "，" : ","), strip: Symbols.commaStrip(zh: zh)), make(.space, .flex),
                       make(.text(zh ? "。" : "."), strip: Symbols.periodStrip(zh: zh)), make(.enter, .enter)]
        } else if grid {
            // 九宫格数字页：底行第 0 格是 ABC（有 🌐 时对半分），其余每格一个键
            bottom += [make(.text("0")), make(.space), make(.enter)]
        } else {
            bottom += [make(.space, .flex), make(.enter, .enter)]
        }
        return r + [bottom]
    }

    /// 数字页上的切换键：图标是切过去之后的样式
    private func gridToggle() -> Item {
        let b = KeyButton(symbol: numGrid ? "textformat.123" : "square.grid.3x3", style: .key)
        b.accessibilityLabel = numGrid ? "切到单排数字" : "切到九宫格数字"
        b.accessibilityIdentifier = "数字键盘样式"
        b.layer.cornerRadius = Self.radius
        let toggle = { [weak self] in
            guard let self else { return }
            numGrid.toggle()
            onFeedback?()
            persistNumGrid(numGrid)
        }
        b.activate = toggle
        return Item(key: .page(.num), button: b, action: toggle)
    }

    // MARK: 布局

    /// 系统 26 键：键高 42、行距 14，键距约为宽度的 2%，第二行缩进半格，
    /// 第三行两侧功能键贴边（约 1.33 键宽）；底行换行约 23.5% 宽
    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height, pad: CGFloat = 2.5
        let gap = (w * 0.0205).rounded(), bgap = (gap * 0.75).rounded()
        let unit = (w - 2 * pad - 9 * gap) / 10, slot = unit + gap
        let sys = (unit * 1.33).rounded()
        let n = CGFloat(rows.count)
        let vgap: CGFloat = h > 200 ? 14 : 8
        let rowH = min(42, floor((h - 8 - (n - 1) * vgap) / n))
        let y0 = (h - n * rowH - (n - 1) * vgap) / 2
        unitWidth = unit
        if grid {
            layoutGrid(w: w, pad: pad, gap: bgap, rowH: rowH, vgap: vgap, y0: y0)
            return
        }
        for (i, row) in rows.enumerated() {
            let y = y0 + CGFloat(i) * (rowH + vgap)
            let hasFlex = row.contains { if case .flex = $0.width { return true }; return false }
            if hasFlex {
                place(row, x0: pad, width: w - 2 * pad, y: y, h: rowH, unit: unit, gap: bgap, sys: sys, enter: (w * 0.235).rounded())
            } else if case .sys = row.first?.width, row.count > 2 {
                // 功能键贴两边，中间的键按格居中
                let mid = row.count - 2
                var x = (w - CGFloat(mid) * slot + gap) / 2
                row[0].button.frame = CGRect(x: pad, y: y, width: sys, height: rowH)
                row[row.count - 1].button.frame = CGRect(x: w - pad - sys, y: y, width: sys, height: rowH)
                for it in row[1...mid] {
                    it.button.frame = CGRect(x: x, y: y, width: unit, height: rowH)
                    x += slot
                }
            } else {
                var x = (w - CGFloat(row.count) * slot + gap) / 2
                for it in row {
                    it.button.frame = CGRect(x: x, y: y, width: unit, height: rowH)
                    x += slot
                }
            }
        }
    }

    /// 九宫格数字页：5 列等宽 × 4 行，中间 3×3 是 1–9；
    /// 底行开头的 ABC（和 🌐）挤在第 0 格，后面每格一个键：切换、0、空格、换行
    private func layoutGrid(w: CGFloat, pad: CGFloat, gap: CGFloat, rowH: CGFloat, vgap: CGFloat, y0: CGFloat) {
        let cw = (w - 2 * pad - 4 * gap) / 5
        let last = rows.count - 1
        for (i, row) in rows.enumerated() {
            let y = y0 + CGFloat(i) * (rowH + vgap)
            let lead = i == last ? row.prefix(while: { $0.key == .page(.abc) || $0.key == .globe }).count : 0
            var col = 0
            for (j, it) in row.enumerated() {
                let x = pad + CGFloat(col) * (cw + gap)
                if j < lead {
                    let inner = (gap * 0.5).rounded()
                    let part = (cw - inner * CGFloat(lead - 1)) / CGFloat(lead)
                    it.button.frame = CGRect(x: x + CGFloat(j) * (part + inner), y: y, width: part, height: rowH)
                } else {
                    it.button.frame = CGRect(x: x, y: y, width: cw, height: rowH)
                }
                if j + 1 >= lead { col += 1 }
            }
        }
    }

    private func place(_ row: [Item], x0: CGFloat, width: CGFloat, y: CGFloat, h: CGFloat, unit: CGFloat, gap: CGFloat,
                       sys: CGFloat, enter: CGFloat) {
        func size(_ wd: Width) -> CGFloat? {
            switch wd {
            case .unit: return unit
            case .sys: return sys
            case .enter: return enter
            case .flex: return nil
            }
        }
        var fixed: CGFloat = 0, flex = 0
        for (i, it) in row.enumerated() {
            if let s = size(it.width) { fixed += s } else { flex += 1 }
            if i < row.count - 1 { fixed += gap }
        }
        let flexW = flex > 0 ? (width - fixed) / CGFloat(flex) : 0
        var x = flex > 0 ? x0 : x0 + (width - fixed) / 2
        for it in row {
            let wd = size(it.width) ?? flexW
            it.button.frame = CGRect(x: x, y: y, width: wd, height: h)
            x += wd + gap
        }
    }

    // MARK: 触摸
    // 整块按键区统一收触摸，落点算到最近的键（键缝、边缘不再是死区）；
    // 按下即反馈、松手上屏；新手指按下时先把还按着的键了结（快速双拇指交替不丢字、不乱序）。

    private final class Track {
        var item: Item
        weak var touch: UITouch?
        var start: CGPoint
        /// 按住够久：再左右拖动就进入光标模式
        var hold: Timer?
        var armed = false
        var cursor = false
        /// 长按条已弹出，松手时按 selected 输入
        var strip = false
        /// 长按动作（Shift 锁定）已触发，松手不再当单击上报
        var consumed = false
        var selected: Int?

        init(_ item: Item, touch: UITouch, at p: CGPoint) {
            self.item = item
            self.touch = touch
            start = p
        }

        var wired: Bool { item.key == .space || item.key == .back }
    }

    /// 有长按条的键按住多久弹出
    private static let pressHold: TimeInterval = 0.38
    /// 其他键按住多久后左右拖动算移光标，拖多远进入
    private static let cursorHold: TimeInterval = 0.3
    private static let cursorDrag: CGFloat = 6

    private var tracks: [(id: ObjectIdentifier, t: Track)] = []
    private let popup = KeyPopup()
    private weak var popupOwner: Track?
    private let strip = SymbolStrip()

    private func nearest(_ p: CGPoint) -> Item? {
        var best: Item?, bd = CGFloat.greatestFiniteMagnitude
        for it in rows.joined() where !it.button.isHidden {
            let f = it.button.frame
            let dx = max(f.minX - p.x, 0, p.x - f.maxX), dy = max(f.minY - p.y, 0, p.y - f.maxY)
            let d = dx * dx + dy * dy
            if d < bd { bd = d; best = it }
        }
        return best
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01, self.point(inside: point, with: event) else { return nil }
        if let it = nearest(point), it.key == .globe { return it.button }
        return self
    }

    private func track(_ touch: UITouch) -> Track? {
        tracks.first { $0.id == ObjectIdentifier(touch) }?.t
    }

    private func began(_ touch: UITouch) {
        rollover()
        layoutIfNeeded()
        let p = touch.location(in: self)
        guard let it = nearest(p), it.key != .globe else { return }
        let t = Track(it, touch: touch, at: p)
        tracks.append((ObjectIdentifier(touch), t))
        onFeedback?()
        if t.wired { return onTrack?(t.item.button, t.item.key, .began, touch) ?? () }
        show(t, down: true)
        let delay = it.hold != nil ? Self.pressHold : (it.strip.isEmpty ? Self.cursorHold : Self.pressHold)
        t.hold = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self, weak t] _ in self?.held(t) }
    }

    private func held(_ t: Track?) {
        guard let t, tracks.contains(where: { $0.t === t }), t.item.button.superview === self else { return }
        if let hold = t.item.hold {
            // 长按 Shift：触发锁定，松手不再算一次点按
            t.consumed = true
            hold()
            onFeedback?()
            return
        }
        if t.item.strip.isEmpty {
            t.armed = true
        } else {
            t.strip = true
            t.selected = nil
            hidePopup()
            onFeedback?()
            strip.show(t.item.strip, over: t.item.button.frame, in: bounds, cell: unitWidth)
        }
    }

    private func moved(_ touch: UITouch) {
        guard let t = track(touch) else { return }
        if t.consumed { return }
        if t.wired { return onTrack?(t.item.button, t.item.key, .moved, touch) ?? () }
        if t.cursor { return onCursor?(t.item.button, .moved, touch) ?? () }
        let p = touch.location(in: self)
        if t.strip {
            // 只按横向位置选格子，手指不用精确落在条上
            let i = strip.index(at: p)
            if i != t.selected {
                t.selected = i
                strip.highlight(i)
                if i != nil { onFeedback?() }
            }
            return
        }
        let dx = abs(p.x - t.start.x)
        if t.armed, dx > Self.cursorDrag, dx > abs(p.y - t.start.y), canCursor?() ?? false {
            show(t, down: false)
            t.cursor = true
            onCursor?(t.item.button, .began, touch)
            onCursor?(t.item.button, .moved, touch)
            return
        }
        // 出了当前键（再宽 4pt）才换键，快打时手指轻微搓动不跳键
        if t.item.button.frame.insetBy(dx: -4, dy: -4).contains(p) { return }
        guard let it = nearest(p), it.button !== t.item.button, it.key != .globe, it.key != .space, it.key != .back else { return }
        show(t, down: false)
        t.item = it
        t.start = p
        show(t, down: true)
    }

    private func ended(_ touch: UITouch, cancelled: Bool) {
        guard let i = tracks.firstIndex(where: { $0.id == ObjectIdentifier(touch) }) else { return }
        finish(tracks.remove(at: i).t, cancelled: cancelled)
    }

    /// 新手指按下：还按着的键先了结；删除停止连删，长按条取消
    private func rollover() {
        let pending = tracks
        tracks = []
        for (_, t) in pending { finish(t, cancelled: t.item.key == .back || t.strip) }
    }

    /// 换页、切换语言等重建键位时，在按的键一律取消
    private func cancelAll() {
        let pending = tracks
        tracks = []
        for (_, t) in pending { finish(t, cancelled: true) }
    }

    private func finish(_ t: Track, cancelled: Bool) {
        t.hold?.invalidate()
        if t.wired || t.cursor {
            let phase: UITouch.Phase = cancelled ? .cancelled : .ended
            if let touch = t.touch { t.wired ? onTrack?(t.item.button, t.item.key, phase, touch) : onCursor?(t.item.button, phase, touch) }
            return
        }
        if t.strip {
            let band = strip.frame.minY - 12
            strip.close()
            show(t, down: false)
            guard !cancelled else { return }
            if let i = t.selected {
                onKey?(.text(t.item.strip[i]))
                return
            }
            // 松手时还在原键上或键与条之间（没够到条）：照普通点按处理
            if let p = t.touch?.location(in: self) {
                let f = t.item.button.frame
                if p.y >= band, p.x >= f.minX - 8, p.x <= f.maxX + 8 { onKey?(t.item.key) }
            }
            return
        }
        show(t, down: false)
        guard !cancelled, !t.consumed else { return }
        // 有自己动作的键（数字页的样式切换）不走「按 key 报给外面」：外面只认得翻页，再报一次等于没反应
        if let action = t.item.action {
            action()
            return
        }
        if let p = t.touch?.location(in: self) { onTap?(t.item.key, p) } else { onKey?(t.item.key) }
    }

    /// 按下态：键变色；字母、符号键弹出放大字
    private func show(_ t: Track, down: Bool) {
        // 换过页后旧按钮已移除，按键值找新按钮
        let b = t.item.button.superview === self ? t.item.button : rows.joined().first { $0.key == t.item.key }?.button
        b?.isHighlighted = down
        let text = Self.pops(t.item.key) ? b?.title(for: .normal) ?? "" : nil
        if down, let b, let text {
            popupOwner = t
            popup.show(text, over: b.frame, in: bounds)
        } else if popupOwner === t {
            hidePopup()
        }
    }

    private func hidePopup() {
        popup.isHidden = true
        popupOwner = nil
    }

    /// 测试用：长按条是否弹出、第 i 格的中心（按键区坐标）
    var isStripOpen: Bool { !strip.isHidden }
    func stripCellCenter(_ i: Int) -> CGPoint? {
        guard !strip.isHidden else { return nil }
        return strip.convert(strip.center(i), to: self)
    }

    private static func pops(_ k: KeyPad.Key) -> Bool {
        switch k {
        case .letter, .text: return true
        default: return false
        }
    }
}

/// 长按弹出的符号条：一行格子盖在按键上方，滑到哪格哪格高亮
final class SymbolStrip: UIView {
    private var labels: [UILabel] = []
    private let pill = UIView()
    private var symbols: [String] = []
    private var cw: CGFloat = 36
    private var gap: CGFloat = 5
    private var hovered: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        layer.zPosition = 10
        layer.cornerRadius = KeyPad.radius
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 2)
        pill.layer.cornerRadius = KeyPad.radius - 1
        addSubview(pill)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: SymbolStrip, _) in v.refresh() }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ symbols: [String], over key: CGRect, in area: CGRect, cell width: CGFloat) {
        self.symbols = symbols
        cw = max(32, width)
        gap = 5
        // 单格（首行的数字）矮一点，不顶出键盘上沿
        let h = symbols.count == 1 ? min(36, key.height) : key.height
        let total = CGFloat(symbols.count) * cw + CGFloat(max(0, symbols.count - 1)) * gap
        let x = min(max(key.midX - total / 2, area.minX + 2.5), area.maxX - total - 2.5)
        frame = CGRect(x: x, y: key.minY - h - 5, width: total, height: h)
        while labels.count < symbols.count {
            let l = UILabel()
            l.textAlignment = .center
            l.font = .systemFont(ofSize: 20, weight: .medium)
            addSubview(l)
            labels.append(l)
        }
        for (i, l) in labels.enumerated() {
            l.isHidden = i >= symbols.count
            guard i < symbols.count else { continue }
            l.text = symbols[i]
            l.frame = cell(i)
        }
        hovered = nil
        refresh()
        isHidden = false
    }

    private func cell(_ i: Int) -> CGRect {
        CGRect(x: CGFloat(i) * (cw + gap), y: 0, width: cw, height: bounds.height)
    }

    /// 横向落在哪一格（上下各放宽 12pt）；完全离开条的范围返回 nil
    func index(at p: CGPoint) -> Int? {
        guard !isHidden, !symbols.isEmpty, p.y >= frame.minY - 12, p.y <= frame.maxY + 12,
              p.x >= frame.minX - gap, p.x <= frame.maxX + gap else { return nil }
        return min(symbols.count - 1, max(0, Int((p.x - frame.minX) / (cw + gap))))
    }

    func highlight(_ i: Int?) {
        hovered = i
        refresh()
    }

    /// 第 i 格的中心（自身坐标）
    func center(_ i: Int) -> CGPoint {
        CGPoint(x: CGFloat(i) * (cw + gap) + cw / 2, y: bounds.midY)
    }

    func close() {
        isHidden = true
        hovered = nil
    }

    private func refresh() {
        let t = traitCollection
        backgroundColor = Theme.key.resolvedColor(with: t)
        pill.backgroundColor = Theme.accent.resolvedColor(with: t)
        pill.isHidden = hovered == nil
        if let hovered, hovered < labels.count {
            pill.frame = cell(hovered).insetBy(dx: 1.5, dy: 1.5)
        }
        for (i, l) in labels.enumerated() {
            l.textColor = i == hovered ? .white : Theme.fg.resolvedColor(with: t)
        }
    }
}

/// 只观察不拦截的触摸跟踪：手势识别器不受屏幕边缘系统手势的延迟，按键区左右两边的键也即按即响
private final class PadTouchTracker: UIGestureRecognizer {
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

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            live.insert(ObjectIdentifier(t))
            onBegan?(t)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        touches.forEach { onMoved?($0) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { end(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { end(touches, cancelled: true) }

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
