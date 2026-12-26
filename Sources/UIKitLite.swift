import AppKit

/// “添加宠物”和欢迎窗口共用的小零件。都是系统自带的控件，跟着系统的浅色、深色走。

class ClosureButton: NSButton {
    var handler: (() -> Void)?
    @objc func fire() { handler?() }
}

/// 每页一个的主按钮：自己画（系统强调色的底、白字），响应回车。
/// 不用系统的默认按钮样式，是因为它在窗口不是 key 窗口时（包括离屏出图）会画成灰的，看不出哪个是主按钮。
final class PrimaryButton: ClosureButton {
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    override var intrinsicContentSize: NSSize {
        let w = (title as NSString).size(withAttributes: [.font: PrimaryButton.font]).width
        return NSSize(width: max(ceil(w) + 24, 58), height: 21)
    }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override func draw(_ dirtyRect: NSRect) {
        let down = cell?.isHighlighted ?? false
        let p = NSBezierPath(roundedRect: bounds, xRadius: 5.5, yRadius: 5.5)
        var fill = BubblePalette.accentFill()
        if down { fill = fill.blended(withFraction: 0.18, of: .black) ?? fill }
        fill.withAlphaComponent(isEnabled ? 1 : 0.4).setFill()
        p.fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: PrimaryButton.font, .foregroundColor: NSColor.white.withAlphaComponent(isEnabled ? 1 : 0.75)]
        let t = title as NSString, ts = t.size(withAttributes: attrs)
        t.draw(at: CGPoint(x: bounds.midX - ts.width / 2, y: bounds.midY - ts.height / 2 + (isFlipped ? -0.5 : 0.5)), withAttributes: attrs)
    }
}

/// 照片角上的“移除”：半透明深底白字，压在任何照片上都看得清
final class PhotoPill: ClosureButton {
    private static let font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    override var intrinsicContentSize: NSSize {
        let w = (title as NSString).size(withAttributes: [.font: PhotoPill.font]).width
        return NSSize(width: ceil(w) + 14, height: 18)
    }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override func draw(_ dirtyRect: NSRect) {
        let down = cell?.isHighlighted ?? false
        NSColor.black.withAlphaComponent(down ? 0.8 : 0.62).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: PhotoPill.font, .foregroundColor: NSColor.white]
        let t = title as NSString, ts = t.size(withAttributes: attrs)
        t.draw(at: CGPoint(x: bounds.midX - ts.width / 2, y: bounds.midY - ts.height / 2), withAttributes: attrs)
    }
}

/// 一张小图加一行字的选项（“写实 / Q 版”）：点图也能选
final class ChoiceCard: NSView {
    var onPick: (() -> Void)?
    private let image: NSImage?
    private let text: String
    private let selected: Bool
    private let picH: CGFloat
    init(image: NSImage?, text: String, selected: Bool, width: CGFloat = 104, picHeight: CGFloat = 72) {
        self.image = image; self.text = text; self.selected = selected; picH = picHeight
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: picHeight + 30))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: picHeight + 30).isActive = true
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(text)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) { onPick?() }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1.5, dy: 1.5)
        let p = NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9)
        (selected ? NSColor.controlAccentColor.withAlphaComponent(0.12) : NSColor.labelColor.withAlphaComponent(0.04)).setFill()
        p.fill()
        (selected ? BubblePalette.accentFill() : NSColor.labelColor.withAlphaComponent(0.18)).setStroke()
        p.lineWidth = selected ? 2 : 1
        p.stroke()
        if let img = image, img.size.width > 0, img.size.height > 0 {
            let box = NSRect(x: 8, y: 24, width: bounds.width - 16, height: picH)
            let k = min(box.width / img.size.width, box.height / img.size.height)
            let w = img.size.width * k, h = img.size.height * k
            NSGraphicsContext.current?.imageInterpolation = .high
            img.draw(in: NSRect(x: box.midX - w / 2, y: box.minY, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1)
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .regular), .foregroundColor: NSColor.labelColor]
        let mark = (selected ? "✓ " : "") + text
        let ts = (mark as NSString).size(withAttributes: attrs)
        (mark as NSString).draw(at: CGPoint(x: bounds.midX - ts.width / 2, y: 6), withAttributes: attrs)
    }
}

/// 应用没有主菜单（只有菜单栏图标），所以窗口自己接 ⌘V ⌘C ⌘X ⌘A ⌘Z ⌘W
final class PlainWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, let k = event.charactersIgnoringModifiers {
            let sel: Selector?
            switch k {
            case "v": sel = #selector(NSText.paste(_:))
            case "c": sel = #selector(NSText.copy(_:))
            case "x": sel = #selector(NSText.cut(_:))
            case "a": sel = #selector(NSText.selectAll(_:))
            case "z": sel = Selector(("undo:"))
            case "w": performClose(nil); return true
            default: sel = nil
            }
            if let s = sel, NSApp.sendAction(s, to: nil, from: self) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

enum UI {
    static func label(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor, width: CGFloat? = nil) -> NSTextField {
        let l: NSTextField
        if let w = width {
            l = NSTextField(wrappingLabelWithString: s)
            l.preferredMaxLayoutWidth = w
            l.widthAnchor.constraint(lessThanOrEqualToConstant: w).isActive = true
        } else {
            l = NSTextField(labelWithString: s)
            l.lineBreakMode = .byTruncatingTail
        }
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.isSelectable = false
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }

    static func button(_ title: String, primary: Bool = false, _ handler: @escaping () -> Void) -> ClosureButton {
        let b = primary ? PrimaryButton(title: title, target: nil, action: #selector(ClosureButton.fire))
                        : ClosureButton(title: title, target: nil, action: #selector(ClosureButton.fire))
        b.target = b
        b.handler = handler
        if primary {
            b.isBordered = false
            b.keyEquivalent = "\r"
        } else {
            b.bezelStyle = .rounded
        }
        b.translatesAutoresizingMaskIntoConstraints = false
        return b
    }

    /// 弱化的文字按钮（不抢主按钮的风头）
    static func link(_ title: String, _ handler: @escaping () -> Void) -> ClosureButton {
        let b = ClosureButton(title: title, target: nil, action: #selector(ClosureButton.fire))
        b.target = b
        b.handler = handler
        b.isBordered = false
        b.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: UI.readable, .underlineStyle: NSUnderlineStyle.single.rawValue])
        b.translatesAutoresizingMaskIntoConstraints = false
        return b
    }

    /// 小字用的颜色：比系统的“次要文字”深一点，深浅色下对窗口底色的对比度都过 4.5:1（次要文字色在浅色下只有 3.8:1）
    static let readable = NSColor(name: nil) { ap in
        ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.66) : NSColor(white: 0, alpha: 0.64)
    }

    static func hstack(_ views: [NSView], spacing: CGFloat = 8, align: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = spacing
        s.alignment = align
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    static func vstack(_ views: [NSView], spacing: CGFloat = 8, align: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.spacing = spacing
        s.alignment = align
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    /// 把一排按钮推到右边用的弹簧
    static func spring() -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.setContentHuggingPriority(.init(1), for: .horizontal)
        v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return v
    }

    static func fixed(_ v: NSView, width: CGFloat? = nil, height: CGFloat? = nil) -> NSView {
        v.translatesAutoresizingMaskIntoConstraints = false
        if let w = width { v.widthAnchor.constraint(equalToConstant: w).isActive = true }
        if let h = height { v.heightAnchor.constraint(equalToConstant: h).isActive = true }
        return v
    }

    /// 缩小了读一张图（不整张解开大图）
    static func image(_ url: URL, maxSide: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide] as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// “✓ 放好了”：系统绿在浅色下太亮，压深一点
    static let doneText = NSColor(name: nil) { ap in
        ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.systemGreen : NSColor(srgbRed: 0.05, green: 0.45, blue: 0.16, alpha: 1)
    }
    /// 当字用的橙色：浅色下系统橙太淡，看不清，用深一点的
    static let orange = NSColor(name: nil) { ap in
        ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.systemOrange : NSColor(srgbRed: 0.70, green: 0.30, blue: 0, alpha: 1)
    }
    static let green = NSColor.systemGreen
    /// 出错的字：系统红当小字用对比度只有 3:1，浅色压深、深色提亮，都过 4.5:1
    static let red = NSColor(name: nil) { ap in
        ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 1, green: 0.45, blue: 0.42, alpha: 1) : NSColor(srgbRed: 0.78, green: 0.10, blue: 0.08, alpha: 1)
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// 浅黄底的一块：接下来有一步要用户自己动手，漏看就做不成的，放进这里面
final class Callout: NSView {
    private static let ground = NSColor(name: nil) { ap in
        ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0.30, green: 0.24, blue: 0.08, alpha: 1) : NSColor(srgbRed: 1, green: 0.95, blue: 0.79, alpha: 1)
    }
    static let pad: CGFloat = 12
    init(_ items: [NSView], width: CGFloat) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let list = UI.vstack(items, spacing: 4)
        addSubview(list)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            list.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Callout.pad), list.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Callout.pad),
            list.topAnchor.constraint(equalTo: topAnchor, constant: 10), list.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        Callout.ground.setFill()
        shape.fill()
        UI.orange.withAlphaComponent(0.4).setStroke()
        shape.stroke()
    }
}

/// 窗口内容的底：自己画窗口底色（离屏出图时没有真窗口替它画）
final class BackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

/// 一张图：fill = 铺满裁掉多的（照片缩略图），否则完整放进去（定妆照）。圆角。
final class PictureView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var fill = true
    var radius: CGFloat = 8
    var checker = false           // 透明图垫一层浅底，看得清边
    /// 点一下要做什么（看大图）。没给就不响应
    var onClick: (() -> Void)? {
        didSet {
            toolTip = onClick == nil ? nil : "点一下看大图"
            setAccessibilityElement(onClick != nil)
            setAccessibilityRole(onClick == nil ? .image : .button)
            window?.invalidateCursorRects(for: self)
        }
    }
    init(image: NSImage?, width: CGFloat, height: CGFloat, fill: Bool = true) {
        self.image = image
        self.fill = fill
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    /// 图占的那一块。完整放进去时框就是图本身的大小，不留灰边
    var box: NSRect {
        guard !fill, let img = image, img.size.width > 0, img.size.height > 0 else { return bounds }
        let k = min(bounds.width / img.size.width, bounds.height / img.size.height)
        let w = img.size.width * k, h = img.size.height * k
        return NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }
    override func resetCursorRects() { if onClick != nil { addCursorRect(box, cursor: .pointingHand) } }
    override func mouseDown(with event: NSEvent) { if onClick == nil { super.mouseDown(with: event) } }
    override func mouseUp(with event: NSEvent) {
        guard let f = onClick else { super.mouseUp(with: event); return }
        if box.contains(convert(event.locationInWindow, from: nil)) { f() }
    }
    override func accessibilityPerformPress() -> Bool {
        guard let f = onClick else { return false }
        f()
        return true
    }
    override func draw(_ dirtyRect: NSRect) {
        let box = self.box
        let path = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        path.fill()
        guard let img = image, img.size.width > 0, img.size.height > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        let k = max(box.width / img.size.width, box.height / img.size.height)
        let w = img.size.width * k, h = img.size.height * k
        NSGraphicsContext.current?.imageInterpolation = .high
        img.draw(in: NSRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.labelColor.withAlphaComponent(0.14).setStroke()
        let line = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        line.lineWidth = 1
        line.stroke()
    }
}

/// 提问页的图怎么摆。画出来的是要主人检查的，尽量大；照片只拿来对照，不比画的大。
/// 两种摆法里挑合适的：左右两栏，或者画的在上、照片在下。每排几张、每张多大，由张数和图的比例算出来。
/// 同一块里的几张一样高，宽按各自的比例：横的竖的混在一起也不留空，照片也不裁
struct PicturePlan {
    static let gap: CGFloat = 8, between: CGFloat = 20, apart: CGFloat = 10
    static let head: CGFloat = 22             // 每块上面那行小标题连同空隙占的高
    static let minFirst: CGFloat = 130        // 第一栏的小标题“画出来的 · 点图看大图”要放得下
    // 下面几个说的都是平均每张多大：面积折成方的，边长多少
    static let minPhoto: CGFloat = 80         // 照片再小就认不出来了
    static let easyPhoto: CGFloat = 125       // 不到这么大，对照起来就费劲
    static let maxBeside: CGFloat = 170, maxBelow: CGFloat = 150

    private(set) var made: [NSSize] = [], madePer = 1
    private(set) var photos: [NSSize] = [], photoPer = 1
    private(set) var stacked = false          // 画的在上、照片在下
    private(set) var size = NSSize.zero       // 整块多大（上下摆时连中间那行小标题，不连最上面那行）
    private var score: CGFloat = -1_000_000

    /// made、photos：画出来的和照片，每张高除以宽；height：整块最高能有多高
    init(made drawn: [CGFloat], photos taken: [CGFloat], width: CGFloat, height: CGFloat) {
        let ratios: [CGFloat] = drawn.map { min(max($0, 0.3), 2.5) }, shots: [CGFloat] = taken.map { min(max($0, 0.3), 2.5) }
        let n = ratios.count, m = shots.count
        if n + m == 0 { return }
        if n == 0 || m == 0 {
            let top: CGFloat = n + m == 1 ? min(height, 260) : height - 40        // 只有一种时别撑满整个窗口
            for p in 1...min(n == 0 ? 4 : 3, n + m) {
                if n == 0 { take(ratios, 1, 0, shots, p, PicturePlan.fit(shots, p, width, top), false) }
                else { take(ratios, p, PicturePlan.fit(ratios, p, width, top), shots, 1, 0, false) }
            }
            return
        }
        // 照片从小到大试十几种，画的占剩下的地方：哪一种合适由 take 打分
        let g = PicturePlan.spread(shots), tall = height - PicturePlan.head
        for p in 1...min(3, n) {
            for step in 0...12 {
                func side(_ most: CGFloat) -> CGFloat { (PicturePlan.minPhoto + (most - PicturePlan.minPhoto) * CGFloat(step) / 12) / g }
                // 左右两栏
                for q in 1...min(3, m) {
                    let t = side(PicturePlan.maxBeside), left: CGFloat = width - PicturePlan.between - PicturePlan.widest(shots, q, t)
                    if left > 0, PicturePlan.span(t, PicturePlan.rows(m, q)) <= tall { take(ratios, p, PicturePlan.fit(ratios, p, left, tall), shots, q, t, false) }
                }
                // 上下两块：照片排成一排；横的多，一排太小，就分两排
                for q in m == 1 ? [1] : [m, (m + 1) / 2] {
                    let t = side(PicturePlan.maxBelow)
                    if PicturePlan.widest(shots, q, t) <= width { take(ratios, p, PicturePlan.fit(ratios, p, width, tall - PicturePlan.apart - PicturePlan.span(t, PicturePlan.rows(m, q))), shots, q, t, true) }
                }
            }
        }
    }

    /// 这一种摆法比手上的好就换上。h、t：画的和照片各多高
    private mutating func take(_ ratios: [CGFloat], _ p: Int, _ h: CGFloat, _ shots: [CGFloat], _ q: Int, _ t: CGFloat, _ below: Bool) {
        let n = ratios.count, m = shots.count
        if (n > 0 && h < 1) || (m > 0 && t < 1) { return }
        let hh: CGFloat = floor(h)
        let big: CGFloat = n > 0 ? hh * PicturePlan.spread(ratios) : 0
        let tt: CGFloat = m == 0 ? 0 : n > 0 ? floor(min(t, big / PicturePlan.spread(shots))) : floor(t)
        let small: CGFloat = m > 0 ? tt * PicturePlan.spread(shots) : 0
        let one = n > 0 ? NSSize(width: PicturePlan.widest(ratios, p, hh), height: PicturePlan.span(hh, PicturePlan.rows(n, p))) : .zero
        let two = m > 0 ? NSSize(width: PicturePlan.widest(shots, q, tt), height: PicturePlan.span(tt, PicturePlan.rows(m, q))) : .zero
        var all = NSSize(width: one.width + two.width, height: max(one.height, two.height))
        if below { all = NSSize(width: max(one.width, two.width), height: one.height + PicturePlan.apart + PicturePlan.head + two.height) }
        else if n > 0 && m > 0 { all.width += PicturePlan.between }
        // 画的越大越好，照片大一点也好，整块太高要扣分
        var points: CGFloat = big + 0.35 * min(small, PicturePlan.maxBeside) - 0.08 * all.height
        if m > 0 { points -= 0.8 * max(0, PicturePlan.easyPhoto - small) }
        if m > 0 && small < PicturePlan.minPhoto - 2 { points -= 1000 }
        if n > 0 && m > 0 && !below && one.width < PicturePlan.minFirst { points -= 1000 }
        if points <= score + 0.5 { return }
        score = points
        made = ratios.map { NSSize(width: floor(hh / $0), height: hh) }; madePer = p
        photos = shots.map { NSSize(width: floor(tt / $0), height: tt) }; photoPer = q
        stacked = below
        size = all
    }

    /// 都是 1 高时，平均每张多大（面积折成方的，边长多少）
    private static func spread(_ ratios: [CGFloat]) -> CGFloat {
        var sum: CGFloat = 0
        for r in ratios { sum += 1 / r.squareRoot() }
        return sum / CGFloat(max(1, ratios.count))
    }
    private static func rows(_ n: Int, _ per: Int) -> Int { (n + per - 1) / per }
    /// k 个边长 s 的连着空隙一共多长；反过来，总长 t 里每个多长
    private static func span(_ s: CGFloat, _ k: Int) -> CGFloat { CGFloat(k) * s + CGFloat(k - 1) * gap }
    private static func each(_ t: CGFloat, _ k: Int) -> CGFloat { (t - CGFloat(k - 1) * gap) / CGFloat(k) }
    /// 每排 per 张、都是 h 高时，每一排各由哪几张组成
    private static func lines(_ ratios: [CGFloat], _ per: Int) -> [[CGFloat]] {
        stride(from: 0, to: ratios.count, by: per).map { Array(ratios[$0..<min($0 + per, ratios.count)]) }
    }
    private static func widest(_ ratios: [CGFloat], _ per: Int, _ h: CGFloat) -> CGFloat {
        var w: CGFloat = 0
        for line in lines(ratios, per) {
            var sum = CGFloat(line.count - 1) * gap
            for r in line { sum += h / r }
            w = max(w, sum)
        }
        return w
    }
    /// 每排 per 张，放得进 width 宽、height 高的最大图高
    private static func fit(_ ratios: [CGFloat], _ per: Int, _ width: CGFloat, _ height: CGFloat) -> CGFloat {
        var h = each(height, rows(ratios.count, per))
        for line in lines(ratios, per) {
            var inverse: CGFloat = 0
            for r in line { inverse += 1 / r }
            h = min(h, (width - CGFloat(line.count - 1) * gap) / inverse)
        }
        return h
    }
}

/// 一排排往下放、放不下就换行
final class FlowView: NSView {
    private let items: [NSView]
    private let cell: NSSize
    private let gap: CGFloat
    private let perRow: Int
    init(items: [NSView], cell: NSSize, width: CGFloat, gap: CGFloat = 10) {
        self.items = items
        self.cell = cell
        self.gap = gap
        perRow = max(1, Int((width + gap) / (cell.width + gap)))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let rows = (items.count + perRow - 1) / perRow
        let h = rows == 0 ? 0 : CGFloat(rows) * cell.height + CGFloat(rows - 1) * gap
        let w = CGFloat(min(items.count, perRow)) * (cell.width + gap) - (items.isEmpty ? 0 : gap)
        widthAnchor.constraint(equalToConstant: max(w, 0)).isActive = true
        heightAnchor.constraint(equalToConstant: h).isActive = true
        for (i, v) in items.enumerated() {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            let r = i / perRow, c = i % perRow
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: CGFloat(c) * (cell.width + gap)),
                v.topAnchor.constraint(equalTo: topAnchor, constant: CGFloat(r) * (cell.height + gap)),
                v.widthAnchor.constraint(equalToConstant: cell.width),
                v.heightAnchor.constraint(equalToConstant: cell.height),
            ])
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// 虚线框：把文件拖进来
final class DropZone: NSView {
    var onDrop: (([URL]) -> Void)?
    var text = "" { didSet { needsDisplay = true } }
    var sub = "" { didSet { needsDisplay = true } }
    var done = false { didSet { needsDisplay = true } }
    private var hot = false { didSet { needsDisplay = true } }
    init(width: CGFloat, height: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let p = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        (hot ? NSColor.controlAccentColor.withAlphaComponent(0.12) : (done ? UI.green.withAlphaComponent(0.08) : NSColor.labelColor.withAlphaComponent(0.04))).setFill()
        p.fill()
        (hot ? NSColor.controlAccentColor : (done ? UI.green : NSColor.tertiaryLabelColor)).setStroke()
        p.lineWidth = 1.5
        if !done { p.setLineDash([5, 4], count: 2, phase: 0) }
        p.stroke()
        let main: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: done ? UI.doneText : UI.readable]
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: UI.readable]
        let a = (text as NSString).size(withAttributes: main), b = sub.isEmpty ? .zero : (sub as NSString).size(withAttributes: small)
        let total = a.height + (sub.isEmpty ? 0 : b.height + 3)
        var y = bounds.midY + total / 2 - a.height
        (text as NSString).draw(at: CGPoint(x: bounds.midX - a.width / 2, y: y), withAttributes: main)
        if !sub.isEmpty {
            y -= b.height + 3
            (sub as NSString).draw(at: CGPoint(x: bounds.midX - b.width / 2, y: y), withAttributes: small)
        }
    }
    private func urls(_ s: NSDraggingInfo) -> [URL] {
        (s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hot = !urls(sender).isEmpty
        return hot ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hot = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hot = false
        let u = urls(sender)
        if u.isEmpty { return false }
        onDrop?(u)
        return true
    }
}

/// 自测出图：把一个（从没上过屏幕的）窗口的内容画成图，外面套一圈示意的窗口边框。合成图，不是截屏。
/// 内容按图层合成。窗口先全透明地排进窗口列表，画完收回：从没排进去的窗口，系统把一部分文字拆成两层，合成时叠着画两遍，
/// 半透明的字色叠两次就显得粗；真窗口里只有一层。
enum WindowShot {
    /// 换了深浅色以后每一层都要重画
    private static func redraw(_ v: NSView) { v.needsDisplay = true; v.subviews.forEach(redraw) }
    static func png(_ window: NSWindow, dark: Bool, scale: CGFloat = 2) -> Data? {
        guard let view = window.contentView else { return nil }
        let ap = NSAppearance(named: dark ? .darkAqua : .aqua)!
        window.appearance = ap
        view.appearance = ap
        let wasIn = window.isVisible, alpha = window.alphaValue, deaf = window.ignoresMouseEvents
        if !wasIn { window.alphaValue = 0; window.ignoresMouseEvents = true; window.orderBack(nil) }
        defer { if !wasIn { window.orderOut(nil); window.alphaValue = alpha; window.ignoresMouseEvents = deaf } }
        view.wantsLayer = true
        redraw(view)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        let bar: CGFloat = 28, pad: CGFloat = 36
        let W = size.width + pad * 2, H = size.height + bar + pad * 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let layer = view.layer else { return nil }
        CATransaction.flush()
        var ok = false
        ap.performAsCurrentDrawingAppearance {
            rep.size = NSSize(width: W, height: H)
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            (dark ? NSColor(calibratedWhite: 0.13, alpha: 1) : NSColor(calibratedWhite: 0.90, alpha: 1)).setFill()
            NSRect(x: 0, y: 0, width: W, height: H).fill()
            let frame = NSRect(x: pad, y: pad, width: size.width, height: size.height + bar)
            let path = NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10)
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow()
            sh.shadowBlurRadius = 22; sh.shadowOffset = NSSize(width: 0, height: -8)
            sh.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.6 : 0.3)
            sh.set()
            NSColor.windowBackgroundColor.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            NSColor.windowBackgroundColor.setFill()
            frame.fill()
            ctx.cgContext.saveGState()
            ctx.cgContext.translateBy(x: pad, y: pad)
            layer.render(in: ctx.cgContext)
            ctx.cgContext.restoreGState()
            // 标题栏
            (dark ? NSColor(calibratedWhite: 0.21, alpha: 1) : NSColor(calibratedWhite: 0.93, alpha: 1)).setFill()
            NSRect(x: pad, y: pad + size.height, width: size.width, height: bar).fill()
            NSColor.separatorColor.setFill()
            NSRect(x: pad, y: pad + size.height - 0.5, width: size.width, height: 1).fill()
            for (i, c) in [NSColor(calibratedRed: 1, green: 0.37, blue: 0.34, alpha: 1), NSColor(calibratedRed: 1, green: 0.74, blue: 0.18, alpha: 1),
                           NSColor(calibratedRed: 0.16, green: 0.79, blue: 0.25, alpha: 1)].enumerated() {
                c.setFill()
                NSBezierPath(ovalIn: NSRect(x: pad + 13 + CGFloat(i) * 20, y: pad + size.height + 8, width: 12, height: 12)).fill()
            }
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor]
            let t = window.title as NSString, ts = t.size(withAttributes: attrs)
            t.draw(at: CGPoint(x: pad + (size.width - ts.width) / 2, y: pad + size.height + (bar - ts.height) / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.black.withAlphaComponent(dark ? 0.6 : 0.18).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            NSGraphicsContext.restoreGraphicsState()
            ok = true
        }
        return ok ? rep.representation(using: .png, properties: [:]) : nil
    }
}
