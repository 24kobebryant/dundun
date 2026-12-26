import AppKit

enum BubbleDecision { case allow, deny, denyStop }

/// 气泡里的一个会话。从上到下：哪个项目、叫什么、在做什么、内容和按钮；状态或时长在右上角
struct BubbleRow {
    enum Dot { case none, orange, green, red, gray, running }
    enum Body {
        case none
        case approval(id: Int, note: String, detail: String, more: Int)
        case go(lines: [String], title: String)           // 几行字（问题的选项），加一个去那个会话的按钮；title 空 = 没有按钮
        case reply(canReply: Bool, points: [String])      // 几行结果；canReply = 带输入框和“去终端回复”按钮
    }
    var sid: String
    var kind: String              // working / approval / waiting / done / failed / stopping
    var rank: Int
    var dot: Dot = .none
    var project = ""              // 项目名；认不出是空的，那一行就不要
    var group = ""                // 列表里按它分组：项目的真实身份；没有项目是空的
    /// 有项目，但会话名和任务都没有：单条和小条里粗体写的是项目名，项目先记在这里，进列表时还放回自己的组（见 listed）
    var home: (key: String, name: String, blank: String)?
    var name = ""                 // 粗体：会话名，没有就是任务
    var task = ""                 // 灰字：任务；和粗体一个意思就是空的
    var doing = ""                // 灰字：在跑时做到哪
    var status = ""               // 要批准、在问你、出错、做完了……；在跑时没有，写时长
    var head = ""                 // 内容里最要紧的一句：要做的动作、问的问题、出错原因、结果
    var since: Date?              // 在跑：这一轮从什么时候开始
    var canJump = true            // 有没有地方可以跳过去
    var place = Place()           // 去哪里（按钮上写“去终端”还是“去 Claude”）
    var note = ""                 // 刚点过、要说一声的话，占灰字那一行
    var body: Body = .none

    var time: String { since.map { TaskTitle.elapsed(since: $0) } ?? "" }
    /// 右上角那一小段
    /// 在列表里的样子：组名已经写了项目，粗体就写内容、做到哪，都没有才写“Claude Code 会话”
    var listed: BubbleRow {
        guard let h = home else { return self }
        var r = self
        r.group = h.key; r.project = h.name
        if !head.isEmpty { r.name = head; r.head = "" } else if !doing.isEmpty { r.name = doing; r.doing = "" } else { r.name = h.blank }
        return r
    }
    var corner: String { since == nil ? status : time }
    /// 做到哪那一行：有话要说时先写它
    var below: String { note.isEmpty ? doing : note }
    /// 列表里粗体下面的那一行灰字：在跑写任务，没有任务写做到哪；其他写结果或要做什么
    var line2: String { !note.isEmpty ? note : since == nil ? (head.isEmpty ? (task.isEmpty ? doing : task) : head) : (task.isEmpty ? doing : task) }
    var hasBody: Bool { if case .none = body { return false } else { return true } }
    var isApproval: Bool { if case .approval = body { return true } else { return false } }
    /// 做完了（或者被停下了），没在问你：看过就收走
    var isOver: Bool { kind == "done" || kind == "finished" }
    /// 不含时长：时长变了就地换字，不用重排
    var key: String { "\(frame)|\(project)|\(group)|\(name)|\(task)|\(below)" }
    /// 只有做到哪、名字、任务在变时，布局的骨架不变
    var frame: String {
        var k = "\(sid)|\(kind)|\(status)|\(dot)|\(since == nil ? 0 : 1)|\(project)|\(group)|\(canJump)\(place.inClaude)"
        k += since == nil ? "|\(name)|\(task)|\(below)|\(head)" : "|\(name.isEmpty)\(task.isEmpty)\(below.isEmpty)"
        switch body {
        case .none: break
        case .approval(let id, _, _, let more): k += "|a\(id)-\(more)"
        case .go(let l, let t): k += "|g\(t)-\(l.joined(separator: "¶"))"
        case .reply(let can, let p): k += "|r\(can ? 1 : 0)-\(p.joined(separator: "¶"))"
        }
        return k
    }
}

/// 一只猫头顶该显示什么。只描述内容，不管位置和动画。
struct BubbleSpec {
    var rows: [BubbleRow]         // 不空闲的会话，最要紧的在前
    var startExpanded = false
    var linger: Double = 0.6      // 鼠标移开或刚展开后多久收起
    var activity: TimeInterval = 0 // 最要紧那个会话最近一次有动静的时间；几只猫挤在一起时同档比这个

    var top: BubbleRow { rows[0] }
    var total: Int { rows.count }
    var isList: Bool { total > 1 }
    var alwaysExpanded: Bool { rows.contains { $0.isApproval } }
    var rank: Int { top.rank }
    /// 换了就重置展开状态和计时
    var identity: String {
        var k = "\(top.sid)|\(top.kind)"
        if case .approval(let id, _, _, _) = top.body { k += "|\(id)" }
        return k
    }
    var contentKey: String { rows.map { $0.key }.joined(separator: "§") }
    var frameKey: String { rows.map { $0.frame }.joined(separator: "§") }
    var times: String { rows.map { $0.time }.joined(separator: "§") }

    /// 列表的摆法：同一个项目的放一起，组的先后看组里最要紧的那条。没有项目的各算各的、放最后；
    /// 正在等用户的（要批准、在问你）例外，照要紧程度排，免得沉到底下看不见。rows 自己已经按要紧程度排好。
    /// 同时有带名字的组时，没项目的写在“其他”下面，免得被当成上一组的；挨着的并成一组
    var groups: [(name: String, other: Bool, rows: [BubbleRow])] {
        var out: [(key: String, name: String, rows: [BubbleRow])] = [], last: [(key: String, name: String, rows: [BubbleRow])] = []
        for r in rows {
            if r.group.isEmpty {
                if r.rank >= 5 { out.append(("", "", [r])) } else { last.append(("", "", [r])) }
            } else if let i = out.firstIndex(where: { $0.key == r.group }) { out[i].rows.append(r) } else { out.append((r.group, r.project, [r])) }
        }
        let all = out + last
        if BubbleSpec.otherName.isEmpty || !all.contains(where: { !$0.key.isEmpty }) { return all.map { ($0.name, false, $0.rows) } }
        var made: [(name: String, other: Bool, rows: [BubbleRow])] = []
        for g in all {
            if g.key.isEmpty, let l = made.last, l.other { made[made.count - 1].rows += g.rows } else { made.append((g.key.isEmpty ? BubbleSpec.otherName : g.name, g.key.isEmpty, g.rows)) }
        }
        return made
    }
    /// 没有项目的那组叫什么；空着就不写
    static let otherName = "其他"
}

final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { true }     // 输入框要能收键盘
    override var canBecomeMain: Bool { false }
}

private final class Flipped: NSView {
    override var isFlipped: Bool { true }
}

/// 批准的命令怎么折行：优先折在连着的空格、&&、||、;、| 后面，不拆开文件名；一个词自己就比一行长才在中间断。
/// 先算好每一行到哪个字为止，再把那一行收到刚好那么宽，由系统“满一行就折”；字一个不改，不插换行，不加连字符
private final class CommandBox: NSTextContainer {
    private var widths: [Int: CGFloat] = [:]            // 从第几个字开始的那一行 → 多宽
    static let slack: CGFloat = 2                       // 比最窄的字窄得多，挤不进下一个字

    convenience init(_ text: NSAttributedString, width: CGFloat) {
        self.init(size: NSSize(width: width, height: 10_000_000))
        let room = width - 2 * lineFragmentPadding, s = text.string as NSString, setter = CTTypesetterCreateWithAttributedString(text)
        var at = 0
        while at < s.length {
            var next = 0, end = 0
            s.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: at, length: 0))
            while at < end {
                let fit = max(CTTypesetterSuggestClusterBreak(setter, at, Double(room)), 1)
                if at + fit >= end { break }
                var cut = at + fit
                while cut < end, CommandBox.isSpace(s.character(at: cut)) { cut += 1 }      // 行尾的空格系统让它伸出去，不占下一行
                if cut >= end { break }
                while cut > at, !CommandBox.canBreak(s, cut) { cut -= 1 }
                if cut == at { cut = at + fit }         // 一整行都是同一个词
                var ink = cut
                while ink > at, CommandBox.isSpace(s.character(at: ink - 1)) { ink -= 1 }
                let w = CTLineGetTypographicBounds(CTTypesetterCreateLine(setter, CFRange(location: at, length: max(ink - at, 1))), nil, nil, nil)
                widths[at] = min(CGFloat(w) + CommandBox.slack, room) + 2 * lineFragmentPadding
                at = cut
            }
            at = next
        }
    }
    private static func isSpace(_ c: unichar) -> Bool { c == 32 || c == 9 }
    /// 第 i 个字前面能不能折
    private static func canBreak(_ s: NSString, _ i: Int) -> Bool {
        let a = s.character(at: i - 1), b = s.character(at: i)
        switch a {
        case 32, 9: return !isSpace(b)
        case 59: return b != 59                                                  // ;
        case 124: return b != 124 && b != 38                                     // |、||；不拆 |&
        case 38: return i > 1 && s.character(at: i - 2) == 38 && b != 38         // &&；不拆 2>&1
        default: return false
        }
    }
    override var isSimpleRectangularTextContainer: Bool { false }
    override func lineFragmentRect(forProposedRect r: NSRect, at i: Int, writingDirection d: NSWritingDirection, remaining: UnsafeMutablePointer<NSRect>?) -> NSRect {
        var out = super.lineFragmentRect(forProposedRect: r, at: i, writingDirection: d, remaining: remaining)
        if let w = widths[i] { out.size.width = min(out.width, w) }
        remaining?.pointee = .zero
        return out
    }
}
/// 自己拿着文字存储：系统不替这样建的文本框保留它
private final class CommandView: NSTextView {
    var storage: NSTextStorage?
}

/// 气泡里能点的一块：列表里的一行，或者只有一个会话时写字的那几行。里面的字不接鼠标，点在哪儿都算点这一块
private final class RowView: NSView {
    override var isFlipped: Bool { true }
    var sid = ""
    var onClick: (() -> Void)?
    var onMenu: ((NSEvent) -> Void)?
    /// 点了有反应的才在鼠标移上去时垫一层底；按下去再深一点，一看就知道点到了
    var tint: (over: CGColor, down: CGColor)?
    private let highlight = CALayer()
    weak var arrow: NSButton?
    /// 只有一个会话时，箭头和名字在同一行：名字长到要用那块地方就不摆箭头
    weak var beside: NSTextField?
    var hovered = false { didSet { show() } }
    fileprivate(set) var down = false { didSet { show() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        highlight.isHidden = true
        layer?.addSublayer(highlight)       // 先放底，后加的字都在它上面
        autoresizesSubviews = false
    }
    required init?(coder: NSCoder) { fatalError() }
    func setHighlight(_ r: NSRect, radius: CGFloat) {
        highlight.frame = r
        highlight.cornerRadius = radius
    }
    /// 底和箭头现在该不该露出来
    func show() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlight.isHidden = tint == nil || !(hovered || down)
        highlight.backgroundColor = down ? tint?.down : tint?.over
        CATransaction.commit()
        arrow?.isHidden = !hovered || !(beside.map { Bubble.textWidth($0.stringValue, $0.font!) + 20 <= $0.frame.width } ?? true)
        needsDisplay = true
    }
    private func inside(_ e: NSEvent) -> Bool { bounds.contains(convert(e.locationInWindow, from: nil)) }
    override func hitTest(_ p: NSPoint) -> NSView? {
        let v = super.hitTest(p)
        return (v as? NSTextField)?.isEditable == false ? self : v
    }
    /// 连着点两下时，头一下可能已经让列表变了样：第二下落在别的会话上不算
    private static var last = ""
    private var ignored = false
    override func mouseDown(with event: NSEvent) {
        ignored = event.clickCount > 1 && RowView.last != sid
        if ignored { return }
        RowView.last = sid
        down = true
    }
    override func mouseDragged(with event: NSEvent) { if !ignored, down != inside(event) { down = inside(event) } }
    override func mouseUp(with event: NSEvent) {
        down = false
        if !ignored, inside(event) { onClick?() }
    }
    override func rightMouseDown(with event: NSEvent) { onMenu?(event) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool {
        guard let f = onClick else { return false }
        f()
        return true
    }
}
/// 没有边框的小按钮：气泡不是当前窗口时，第一下就要点得到
private final class IconButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 气泡自己的配色。毛玻璃透出来的底色管不住（深色桌面上很暗，浅色窗口上发灰），
/// 所以在毛玻璃上垫一层半透明的底，文字用固定的颜色，
/// 保证不管气泡后面是什么，正文和小字对实际背景的对比度都不低于 4.5:1（见 contrastReport）。
struct BubblePalette {
    let dark: Bool
    /// 垫在毛玻璃上的底
    var underlay: NSColor {
        dark ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.118, alpha: 0.72) : NSColor(srgbRed: 0.985, green: 0.985, blue: 0.985, alpha: 0.72)
    }
    /// 描边：深色是一条浅色细线，把气泡从深色背景上托出来；浅色是一条很淡的深色线，配合窗口阴影
    var stroke: NSColor { dark ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.18) : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.14) }
    var strokeWidth: CGFloat { dark ? 0.75 : 0.5 }
    private var ink: CGFloat { dark ? 1 : 0 }
    func ink(_ a: CGFloat) -> NSColor { NSColor(srgbRed: ink, green: ink, blue: ink, alpha: a) }
    var text: NSColor { ink(dark ? 0.92 : 0.88) }        // 第一行、正文、命令区
    var text3: NSColor { ink(dark ? 0.62 : 0.58) }       // “其他”这种不是真名字的组名
    var text2: NSColor { ink(dark ? 0.78 : 0.66) }       // 第二行小字
    var faint: NSColor { ink(0.35) }                     // 不是字：空闲的小点
    var wash: NSColor { ink(dark ? 0.08 : 0.06) }        // 命令区、次按钮、数字角标的底
    var hairline: NSColor { ink(0.12) }
    var placeholder: NSColor { ink(dark ? 0.62 : 0.56) } // 输入框占位字：比小字淡，但对输入框的底不低于 3:1
    /// 状态的颜色：第一行开头的字和小点。对气泡的底不低于 4.5:1
    var need: NSColor { dark ? NSColor(srgbRed: 1, green: 0.66, blue: 0.26, alpha: 1) : NSColor(srgbRed: 0.66, green: 0.31, blue: 0, alpha: 1) }
    var bad: NSColor { dark ? NSColor(srgbRed: 1, green: 0.52, blue: 0.48, alpha: 1) : NSColor(srgbRed: 0.74, green: 0.14, blue: 0.11, alpha: 1) }
    var good: NSColor { dark ? NSColor(srgbRed: 0.45, green: 0.85, blue: 0.55, alpha: 1) : NSColor(srgbRed: 0.07, green: 0.44, blue: 0.19, alpha: 1) }
    var idleControl: NSColor { ink(dark ? 0.46 : 0.42) } // 未激活的发送按钮：次要色，看得见但不抢眼

    /// 主按钮的底色：系统强调色，必要时压暗到白字对它不低于 4.5:1
    static func accentFill() -> NSColor {
        let base = (NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1))
        var c = base
        var k: CGFloat = 0
        while BubblePalette.ratio(BubblePalette.rgb(.white), BubblePalette.rgb(c)) < 4.5, k < 0.6 {
            k += 0.04
            c = base.blended(withFraction: k, of: .black) ?? base
        }
        return c
    }

    // MARK: 对比度（WCAG 2.x）

    typealias RGB = (r: CGFloat, g: CGFloat, b: CGFloat)
    static func rgb(_ c: NSColor) -> RGB {
        let s = c.usingColorSpace(.sRGB) ?? c
        return (s.redComponent, s.greenComponent, s.blueComponent)
    }
    /// 半透明的 top 盖在不透明的 under 上
    static func over(_ top: NSColor, _ under: RGB) -> RGB {
        let s = top.usingColorSpace(.sRGB) ?? top
        let a = s.alphaComponent
        return (s.redComponent * a + under.r * (1 - a), s.greenComponent * a + under.g * (1 - a), s.blueComponent * a + under.b * (1 - a))
    }
    static func luminance(_ c: RGB) -> CGFloat {
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }
    static func ratio(_ a: RGB, _ b: RGB) -> CGFloat {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// 各种字对它实际背景的对比度。glass 是毛玻璃透出来的颜色（不透明）。
    func contrastReport(glass: RGB) -> [String: Double] {
        let bg = BubblePalette.over(underlay, glass)
        let block = BubblePalette.over(wash, bg)
        func r(_ fg: NSColor, _ on: RGB) -> Double { Double((BubblePalette.ratio(BubblePalette.over(fg, on), on) * 100).rounded() / 100) }
        let accent = BubblePalette.rgb(BubblePalette.accentFill())
        return ["1 第一行/正文": r(text, bg), "2 第二行小字": r(text2, bg), "2b 组名“其他”": r(text3, bg), "3 命令区等宽字": r(text, block),
                "4 次按钮文字": r(text, block), "5 数字角标": r(text, block),
                "6 主按钮白字": Double((BubblePalette.ratio((1, 1, 1), accent) * 100).rounded() / 100),
                "7 输入框占位字（要求 3:1）": r(placeholder, block),
                "8 未激活的发送按钮（图形，要求 3:1）": r(idleControl, bg),
                "9 状态字 要你管": r(need, bg), "9 状态字 出错": r(bad, bg), "9 状态字 做完": r(good, bg)]
    }
}

/// 气泡的底和描边：垫在毛玻璃上面、内容下面。描边画在轮廓以内，不会被窗口边缘裁掉一半。
private final class ChromeView: NSView {
    var path = NSBezierPath() { didSet { needsDisplay = true } }
    var palette = BubblePalette(dark: false) { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        palette.underlay.setFill()
        bounds.fill()
        palette.stroke.setStroke()
        let p = path.copy() as! NSBezierPath
        p.lineWidth = palette.strokeWidth * 2      // 一半在轮廓外，被裁掉
        p.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// 气泡在某个状态（展开或收起）下该摆在哪。只是算出来比较，不动界面。
struct BubbleGeo {
    var ideal: NSRect                     // 气泡身体（不含尾巴）
    var tip: CGPoint                      // 尾巴尖，指着自己的猫
    var edge: Bubble.Edge
    var range: ClosedRange<CGFloat>       // 最多能左右挪多少，尾巴仍然指着自己的猫
    var bounds: NSRect                    // 所在屏幕的可用范围
}

/// 自己画的圆角按钮：主按钮用系统强调色，次按钮是浅灰底
final class PillButton: NSButton {
    var primary = false
    var palette = BubblePalette(dark: false)
    var armed = true { didSet { needsDisplay = true } }
    override var intrinsicContentSize: NSSize {
        let w = (title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 12)]).width
        return NSSize(width: max(ceil(w) + 22, 30), height: 24)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let on = isEnabled && armed
        let path = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        if primary {
            BubblePalette.accentFill().withAlphaComponent(on ? (isHighlighted ? 0.78 : 1) : 0.45).setFill()
        } else {
            (isHighlighted ? palette.ink(0.18) : palette.wash).setFill()
        }
        path.fill()
        let color: NSColor = primary ? .white : (on ? palette.text : palette.ink(0.4))
        let s = NSAttributedString(string: title, attributes: [.font: font ?? NSFont.systemFont(ofSize: 12), .foregroundColor: color])
        let sz = s.size()
        s.draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2 - 0.5))
    }
}

/// 回复框的结果：文字有没有放进剪贴板、终端应用有没有切过去
struct ReplyOutcome {
    var copied = false
    var wentToTerminal = false
}

/// 能滚动的区域：上面或下面还有内容时，那一头最后 14 点从不透明渐隐到完全透明（最边上 2 点已经全透明，
/// 露出来的半行字不会像是和下面的东西叠在一起）；滚到头渐隐消失。
final class FadeScrollView: NSScrollView {
    static let fade: CGFloat = 14
    private let fadeMask = CAGradientLayer()
    private(set) var fadeTop = false
    private(set) var fadeBottom = false
    /// 渐隐的曲线：（离边缘多远 / 14 点，不透明度）
    static let stops: [(CGFloat, CGFloat)] = [(0, 0), (0.14, 0), (0.55, 0.38), (1, 1)]
    var hasFadeMask: Bool { layer?.mask === fadeMask }

    /// 自测合成图用：图层蒙版画不进 cacheDisplay 的结果里，这里按同一条曲线把这块区域的边缘擦淡。
    /// rect = 这个滚动区域在目标位图里的位置（y 向上）。
    func debugApplyFade(in rect: NSRect) {
        guard hasFadeMask, let g = NSGraphicsContext.current else { return }
        let fade = min(FadeScrollView.fade, rect.height * 0.45)
        let grad = NSGradient(colors: FadeScrollView.stops.map { NSColor.black.withAlphaComponent(1 - $0.1) },
                              atLocations: FadeScrollView.stops.map { $0.0 }, colorSpace: .deviceRGB)
        g.saveGraphicsState()
        g.compositingOperation = .destinationOut
        if fadeBottom { grad?.draw(in: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: fade), angle: 90) }
        if fadeTop { grad?.draw(in: NSRect(x: rect.minX, y: rect.maxY - fade, width: rect.width, height: fade), angle: -90) }
        g.restoreGraphicsState()
    }

    func enableFade() {
        wantsLayer = true
        fadeMask.startPoint = CGPoint(x: 0.5, y: 0)
        fadeMask.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.mask = fadeMask
        updateFade()
    }
    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        updateFade()
    }
    func updateFade() {
        guard let doc = documentView, layer?.mask === fadeMask, bounds.height > 1 else { return }
        let vis = contentView.bounds
        let above = vis.minY > 0.5, below = vis.maxY < doc.frame.height - 0.5
        // 文档是翻转坐标（y 向下）：above = 上面还有，below = 下面还有
        fadeTop = above
        fadeBottom = below
        let f = min(FadeScrollView.fade / bounds.height, 0.45)
        let on = NSColor.black.cgColor, off = NSColor.black.withAlphaComponent(0).cgColor
        // 蒙版的坐标跟着图层：图层翻转时 0 在上
        let flippedLayer = layer?.isGeometryFlipped ?? false
        let first = flippedLayer ? above : below, last = flippedLayer ? below : above
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.frame = layer?.bounds ?? bounds
        let stops = FadeScrollView.stops
        var colors: [CGColor] = [], locs: [NSNumber] = []
        for (t, a) in stops {                       // 这一头：从边上往里
            colors.append(first ? NSColor.black.withAlphaComponent(a).cgColor : on)
            locs.append(NSNumber(value: Double(f * t)))
        }
        for (t, a) in stops.reversed() {            // 另一头
            colors.append(last ? NSColor.black.withAlphaComponent(a).cgColor : on)
            locs.append(NSNumber(value: Double(1 - f * t)))
        }
        _ = off
        fadeMask.colors = colors
        fadeMask.locations = locs
        CATransaction.commit()
    }
}

/// 猫头顶的气泡：毛玻璃底、带一个指向猫的小尾巴。
/// 平时是一颗小胶囊，需要你的时候展开；一只猫管多个会话时展开成列表。
/// 批准只可能由这里的按钮点击发出。
final class Bubble: NSObject, NSTextFieldDelegate {
    static var hiddenForTest = false     // 自测：气泡窗口全透明，不出现在屏幕上
    var stageShown = false { didSet { panel.alphaValue = (Bubble.hiddenForTest && !stageShown) ? 0 : curAlpha } }   // 真截屏：这一只临时显形几秒

    static let hintTime: Double = 5       // 点了“复制并去终端”之后的提示写几秒
    static let maxWidth: CGFloat = 300
    static let tailH: CGFloat = 7
    static let tailW: CGFloat = 14
    static let maxTail: CGFloat = 48      // 尾巴最长拉到这么长，再挤就不抬高了，直接盖在旁边的胶囊上
    static let wedgeW: CGFloat = 16       // 拉长后的尾巴是楔形，根部这么宽
    static let textX: CGFloat = 24        // 展开后所有文字的左边；小点在它左边
    static let padX: CGFloat = 12
    static let capsuleMax: CGFloat = 264  // 小胶囊最宽
    static let gap: CGFloat = 6           // 尾巴尖离猫头
    static let rowH: CGFloat = 43         // 列表里一个会话：两行；没有灰字的是一行
    static let rowH1: CGFloat = 27
    static let listRight: CGFloat = 276   // 列表里状态的右边。再往右是悬停箭头的位置，平时就空着

    enum Edge { case bottom, top }        // 尾巴在气泡的哪条边

    private let panel: BubblePanel
    private let root = NSView()
    private let effect = NSVisualEffectView()
    private let chrome = ChromeView()     // 垫在毛玻璃上的底和描边
    private let clip = Flipped()          // 裁掉动画过程中超出气泡的内容
    private var content: NSView?

    private(set) var spec: BubbleSpec?
    private(set) var expanded = false     // 现在实际摆出来的样子
    private var wanted = false            // 不考虑别的气泡时，它自己想不想展开
    private(set) var boost = 0            // 2 = 正在输入框里打字，1 = 鼠标停在猫或气泡上；挤的时候优先展开
    private var hoverUntil: CFTimeInterval = 0
    private var ctx: (head: CGPoint, feet: CGPoint, visible: NSRect, ceiling: CGFloat, sitTop: CGFloat)?
    private var sizeCache: [String: (size: CGSize, radius: CGFloat)] = [:]
    private var sizeCacheFor = ""
    private var measuring = false
    private(set) var crowded = false      // 因为挤，被收成了小胶囊
    private var tailLen: CGFloat = Bubble.tailH
    private var curTail: CGFloat = Bubble.tailH
    private var builtKey = ""
    private var bodySize = CGSize(width: 38, height: 22)
    private var radius: CGFloat = 11
    private var collapseAt: CFTimeInterval = 0
    private var openRow: String?          // 列表里展开的那一行
    private var userClosedRow: String?    // 用户自己收起过的那一行（不再自动展开）
    private var reading: String?          // 做完的、用户点开在看的那一行：合上了就是看完了（见 onRead）
    private var rowViews: [(sid: String, view: RowView)] = []
    private var hoverRow: String?
    private var currentPermission = 0
    private weak var input: NSTextField?
    private weak var sendButton: PillButton?
    private weak var replyHintLabel: NSTextField?
    private var currentReplySid: String?
    /// 点了“复制并去终端”之后的短提示（哪一个会话、写什么、到什么时候）
    private var replyHint: (sid: String, text: String, until: CFTimeInterval)?
    private var replyPlace = Place()          // 回复框是哪一种会话的：按钮写“去终端回复”还是“去 Claude 回复”
    private weak var moreButton: PillButton?
    /// 现在一共几只猫有气泡（由 BubbleLayout 每帧告诉它）。不止一只、或者被挤成胶囊时，胶囊上写项目名
    var peers = 1
    /// 被它盖住、同样在等你的气泡有几个（由 BubbleLayout 告诉它），写在标题行右边
    var waitingOthers = 0
    /// 挤到写内容的胶囊也排不开时，BubbleLayout 让它只写状态
    var plainCapsule = false
    /// 在跑的那几行：标题、做到哪、时长三个标签，过一分钟或换一句话时就地换字
    private struct Live { let sid: String; let project: NSTextField?; let name: NSTextField; let task: NSTextField?; let doing: NSTextField?; let time: NSTextField; let list: Bool }
    private var live: [Live] = []
    private var shownEdge: Edge = .bottom
    private var armButtons: [PillButton] = []
    private var maxListHeight: CGFloat = 400     // 列表这一次最多多高（见 placeList）
    private var halfScreen: CGFloat = 400        // 再空也不超过半个屏幕高
    private weak var listScroll: FadeScrollView?
    private(set) var debugText = ""

    // 布局结果（屏幕坐标）
    private(set) var ideal = NSRect.zero
    private(set) var tip = CGPoint.zero
    private(set) var edge: Edge = .bottom
    private var cur: NSRect?
    private var curTipX: CGFloat = 0
    private var curAlpha: CGFloat = 0
    private var shapePath = NSBezierPath()
    private var shapeKey = ""

    // 自测用
    var forcedAppearance: NSAppearance? { didSet { panel.appearance = forcedAppearance; builtKey = ""; shapeKey = ""; sizeCacheFor = "" } }
    var forcedExpanded: Bool?
    var forcedHover = false
    var forcedHold = false                // 自测：当作鼠标正停在气泡上
    /// 这一刻气泡不该跟着猫头挪（PetController 每帧来问）
    private(set) var holdsStill = false
    /// 鼠标刚从气泡上移开、或者不在打字了：之前压着没改的项目名可以改了
    var onRelease: (() -> Void)?
    /// 刚认出项目、只是上沿长出一行：长高的过程里下面的字钉住不动
    private var pinBottom = false
    var forcedHoverRow: String?
    var ignoreMouse = false
    /// 自测合成图用：面板位置、轮廓、内容视图、透明度、是不是深色
    var debugParts: (frame: NSRect, path: NSBezierPath, view: NSView, alpha: CGFloat, dark: Bool)? {
        guard isVisible else { return nil }
        return (panel.frame, shapePath, root, curAlpha, isDark)
    }
    /// 内容和边框（不含毛玻璃底）
    func debugContent() -> NSBitmapImageRep? {
        guard let r = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
        // 滚动区域的渐隐是图层蒙版，cacheDisplay 画不出来：把滚动区域单独画一遍、按同一条曲线擦淡，再叠回去
        var scrolls: [FadeScrollView] = []
        func walk(_ v: NSView) {
            if let sc = v as? FadeScrollView, sc.hasFadeMask, !sc.isHidden { scrolls.append(sc); return }
            for c in v.subviews { walk(c) }
        }
        walk(clip)
        effect.isHidden = true
        scrolls.forEach { $0.isHidden = true }
        root.cacheDisplay(in: root.bounds, to: r)
        effect.isHidden = false
        scrolls.forEach { $0.isHidden = false }
        for sc in scrolls {
            guard let sr = sc.bitmapImageRepForCachingDisplay(in: sc.bounds) else { continue }
            sc.cacheDisplay(in: sc.bounds, to: sr)
            if let g = NSGraphicsContext(bitmapImageRep: sr) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = g
                sc.debugApplyFade(in: NSRect(origin: .zero, size: sc.bounds.size))
                g.flushGraphics()
                NSGraphicsContext.restoreGraphicsState()
            }
            if let g = NSGraphicsContext(bitmapImageRep: r) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = g
                sr.draw(in: sc.convert(sc.bounds, to: root), from: .zero, operation: .sourceOver, fraction: 1,
                        respectFlipped: false, hints: nil)
                g.flushGraphics()
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        return r
    }
    func debugOpen(row: String?) { openRow = row; userClosedRow = nil; builtKey = "" }
    /// 自测量对比度用：气泡里每一段字是什么、在屏幕上的哪一块
    func debugTextRects() -> [(kind: String, text: String, rect: NSRect)] {
        guard isVisible else { return [] }
        var out: [(String, String, NSRect)] = []
        let origin = panel.frame.origin
        func screen(_ v: NSView, _ r: NSRect) -> NSRect {
            let w = v.convert(r, to: nil)
            return NSRect(x: w.minX + origin.x, y: w.minY + origin.y, width: w.width, height: w.height)
        }
        func walk(_ v: NSView, _ outer: NSRect) {
            if v.isHidden { return }
            var within = outer
            if let sc = v as? NSScrollView { within = outer.intersection(screen(sc, sc.bounds)) }
            if let b = v as? PillButton {
                out.append((b.primary ? "主按钮文字" : "次按钮文字", b.title, screen(b, b.bounds.insetBy(dx: 3, dy: 3))))
            } else if let t = v as? NSTextView {
                out.append(("命令区等宽字", String(t.string.prefix(16)), screen(t, t.visibleRect.insetBy(dx: 4, dy: 4))))
            } else if let l = v as? NSTextField, l.isEditable {
                if l.stringValue.isEmpty, l.placeholderAttributedString != nil {
                    let w = (l.placeholderAttributedString?.size().width ?? 40) + 2
                    out.append(("输入框占位字", l.placeholderAttributedString?.string ?? "", screen(l, NSRect(x: 0, y: 0, width: min(w, l.bounds.width), height: l.bounds.height))))
                }
            } else if let l = v as? NSTextField, !l.stringValue.isEmpty {
                let f = l.font ?? NSFont.systemFont(ofSize: 12)
                let bold = NSFontManager.shared.weight(of: f) >= 8
                let kind: String
                switch f.pointSize {
                case 13: kind = "第一行"
                case 12.5: kind = "列表里的项目名"
                case 12: kind = bold ? "项目名和状态" : "正文"
                case 11.5: kind = "胶囊文字"
                case 10.5: kind = "数字角标"
                default: kind = bold ? "第一行" : "第二行小字"
                }
                // 滚出去或被裁掉一半的行不量
                let r = screen(l, l.bounds)
                if within.insetBy(dx: -1, dy: -1).contains(r) { out.append((kind, String(l.stringValue.prefix(16)), r)) }
            }
            for c in v.subviews { walk(c, within) }
        }
        walk(clip, screen(clip, clip.bounds))
        return out
    }
    /// 自测用：每个可滚动区域的渐隐状态（蒙版在不在、哪一头在渐隐、区域多高）
    var debugFades: [[String: Any]] {
        var out: [[String: Any]] = []
        func walk(_ v: NSView) {
            if let sc = v as? FadeScrollView {
                out.append(["mask": sc.hasFadeMask, "top": sc.fadeTop, "bottom": sc.fadeBottom, "height": Double(sc.bounds.height)])
            }
            for c in v.subviews { walk(c) }
        }
        walk(clip)
        return out
    }
    var debugLevel: NSWindow.Level { get { panel.level } set { panel.level = newValue } }
    var shownAlpha: CGFloat { curAlpha }
    /// 自测出图用：“⋯”按钮在屏幕上的位置，和点开后菜单里的条目（nil = 分隔线）
    var debugMoreButton: NSRect? {
        guard isVisible, let b = moreButton, b.window != nil else { return nil }
        let w = b.convert(b.bounds, to: nil)
        return NSRect(x: w.minX + panel.frame.minX, y: w.minY + panel.frame.minY, width: w.width, height: w.height)
    }
    var moreMenuTitles: [String?] { ["拒绝并停止", nil, morePlace.title()] }
    private var morePlace = Place()
    var debugReplySid: String? { input == nil ? nil : currentReplySid }
    var debugReplyState: (field: String, button: String, hint: String) {
        (input?.stringValue ?? "", sendButton?.title ?? "", replyHintLabel?.stringValue ?? "")
    }
    func debugSend() { sendClicked() }
    /// 自测用：给回复框输入焦点、把光标放到第几个字；返回现在的焦点、选区和字
    func debugFocus(select: Int?) -> [String: Any] {
        if let n = select, let f = input {
            f.window?.makeFirstResponder(f)
            f.currentEditor()?.selectedRange = NSRange(location: n, length: 0)
        }
        let r = input?.currentEditor()?.selectedRange
        return ["focus": input?.currentEditor() != nil, "at": r?.location ?? -1, "length": r?.length ?? -1, "text": input?.stringValue ?? ""]
    }
    /// 自测用：往回复框里填字，不发送
    func debugType(_ t: String) {
        input?.stringValue = t
        refreshReplyButton()
    }
    /// 自测用：把可滚动的区域滚到某个位置（0 = 顶，1 = 底）
    func debugScroll(to t: CGFloat) {
        func walk(_ v: NSView) {
            if let sc = v as? FadeScrollView, let doc = sc.documentView {
                let maxY = max(doc.frame.height - sc.contentView.bounds.height, 0)
                sc.contentView.scroll(to: NSPoint(x: 0, y: maxY * min(max(t, 0), 1)))
                sc.reflectScrolledClipView(sc.contentView)
            }
            for c in v.subviews { walk(c) }
        }
        walk(clip)
    }

    var onDecision: ((Int, BubbleDecision) -> Void)?
    /// 回复框的按钮被点了：(会话, 框里的字)。字不为空时由对方放进剪贴板，再切到那个会话
    var onReply: ((String, String) -> ReplyOutcome)?
    var onTerminal: ((String) -> Void)?   // 去哪个会话（见 Place）
    var onRead: ((String) -> Void)?       // 做完的一条点开看完了
    var onRowMenu: ((String, NSEvent, NSView) -> Void)?   // 在列表的某一行上点了右键

    override init() {
        panel = BubblePanel(contentRect: NSRect(x: 0, y: 0, width: 60, height: 40),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true      // 点了输入框才拿键盘焦点
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.alphaValue = 0

        root.wantsLayer = true
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        root.addSubview(effect)
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        root.addSubview(clip)
        root.addSubview(chrome, positioned: .above, relativeTo: effect)
        panel.contentView = root
    }

    var isVisible: Bool { panel.isVisible && curAlpha > 0.01 }
    /// 还在挪位置、变大小或渐显渐隐（主循环据此决定要不要保持 60 拍）
    private(set) var animating = false
    var frame: NSRect { cur ?? .zero }
    var rank: Int { spec?.rank ?? -1 }
    var key: String { spec == nil ? "" : "\(spec!.identity)\(expanded ? "+" : "")" }
    var settled: Bool { cur == nil || (cur! == lastTarget && abs(curTail - tailLen) < 0.01) }

    func setSpec(_ s: BubbleSpec?) {
        let old = spec?.identity, previous = spec
        spec = s
        elapsedSeen = TaskTitle.clock
        // 点开过的那一行没了，或者又干起活来了：不再记着，免得它下次自己开着
        if let r = reading, !(s?.rows.contains { $0.sid == r && $0.isOver } ?? false) { reading = nil }
        if let o = openRow, !(s?.rows.contains { $0.sid == o && $0.hasBody } ?? false) { openRow = nil }
        guard let s = s else { return }
        if let o = previous, expanded, curAlpha > 0, o.rows.map({ $0.sid }) == s.rows.map({ $0.sid }), zip(o.rows, s.rows).contains(where: { $0.project != $1.project || $0.group != $1.group }) { pinBottom = true }
        // 骨架没变，只是时长、做到哪变了：就地换字，不重排（重排会打断输入法、把已打的字全选）
        if let old = previous, expanded, curAlpha > 0, !live.isEmpty, s.frameKey == old.frameKey, s.contentKey + s.times != old.contentKey + shownTimes,
           builtKey == buildKey(old, expanded: true, open: openRow(old, expanded: true)) {
            for v in live { if let r = s.rows.first(where: { $0.sid == v.sid }) { fill(v, r) } }
            shownTimes = s.times
            builtKey = buildKey(s, expanded: true, open: openRow(s, expanded: true))
            sizeCache[builtKey] = (bodySize, radius)
            writeDebug(s)
        }
        if s.identity != old {
            pinBottom = false
            wanted = s.alwaysExpanded || s.startExpanded
            collapseAt = CACurrentMediaTime() + s.linger
            userClosedRow = nil
        }
    }

    private var shownTimes = ""

    /// 在跑的一行：时长靠右、完整写出来；同一行的项目名或会话名占剩下的地方，太长截断
    private func fill(_ v: Live, _ r: BubbleRow) {
        func put(_ l: NSTextField?, _ t: String) { l?.stringValue = t; l?.toolTip = t }
        put(v.name, r.name)
        put(v.task, v.list ? r.line2 : r.task)
        put(v.doing, r.below)
        v.time.stringValue = r.time
        let right = v.time.frame.maxX, w = ceil(Bubble.textWidth(r.time, v.time.font!)) + 4
        v.time.frame = NSRect(x: right - w, y: v.time.frame.minY, width: w, height: v.time.frame.height)
        let first = v.project ?? v.name
        first.frame.size.width = right - w - 8 - first.frame.minX
        rowViews.first { $0.sid == r.sid }?.view.show()      // 名字换长了，箭头要让开
    }

    /// 自测看的文字版
    private func writeDebug(_ s: BubbleSpec) {
        // 单条：“[项目] 粗体 ‖ 状态或时长”，下面依次是 任务、做到哪、内容里的那一句
        func one(_ r: BubbleRow) -> String {
            "[\(r.project)] \(r.name)" + (r.corner.isEmpty ? "" : " ‖ \(r.corner)")
        }
        func inside(_ r: BubbleRow) -> String {
            switch r.body {
            case .none: return ""
            case .approval(_, let note, let detail, _): return (note.isEmpty ? "" : "\n说明 \(note)") + "\n\(detail)"
            case .go(let l, let t): return l.map { "\n\($0)" }.joined() + (t.isEmpty ? "" : "\n<\(t)>")
            case .reply(let can, let p): return p.map { "\n\($0)" }.joined() + (can ? "\n<回复框>" : "")
            }
        }
        let others = waitingOthers > 0 ? " 〔还有 \(waitingOthers) 个在等〕" : ""
        if s.isList {
            debugText = "{列表 \(s.total)}" + s.groups.map { g in
                (g.name.isEmpty ? "\n# " : "\n# \(g.name)") + g.rows.map { r in
                    "\n· \(r.name)" + (r.corner.isEmpty ? "" : " ‖ \(r.corner)") + (r.line2.isEmpty ? "" : "\n  \(r.line2)") + (r.sid == openRow ? inside(r) : "")
                }.joined()
            }.joined() + others
        } else {
            let r = s.top
            debugText = one(r) + others + [r.task.isEmpty ? "" : "任务 \(r.task)", r.below, r.head].filter { !$0.isEmpty }.map { "\n" + $0 }.joined() + inside(r)
        }
    }

    func hideNow() {
        spec = nil
        cur = nil
        curAlpha = 0
        builtKey = ""
        crowded = false
        panel.alphaValue = 0
        panel.orderOut(nil)
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func draw(_ block: () -> Void) {
        root.effectiveAppearance.performAsCurrentDrawingAppearance(block)
    }

    // MARK: 每帧第一步：它自己想不想展开

    /// head = 猫头顶最高点，feet = 落地点（屏幕坐标）。返回 false 表示这帧不显示。
    /// 这一步只决定“不考虑别的气泡时想不想展开”，不动界面；
    /// 真正摆成什么样由 realize 定（几只猫挤在一起时，不够要紧的会被收成小胶囊）。
    /// ceiling = 猫头正要去的最高处（起跳的那一刻就是整跳的最高点），sitTop = 坐着时头顶在哪：
    /// 列表放哪边按坐着算（跳一下不换边），放头顶时高度按 ceiling 算。
    func plan(head: CGPoint, feet: CGPoint, ceiling: CGFloat, sitTop: CGFloat, catHover: Bool, mouse: CGPoint) -> Bool {
        guard let s = spec else { ctx = nil; holdsStill = false; return false }
        let now = CACurrentMediaTime()
        let inputBusy = input.map { $0.currentEditor() != nil || !$0.stringValue.isEmpty } ?? false
        // 鼠标正停在气泡上、或者输入框正在输入：气泡不跟着猫头挪，免得点错按钮
        let held = holdsStill
        defer { if held, !holdsStill { DispatchQueue.main.async { [weak self] in self?.onRelease?() } } }
        holdsStill = isVisible && (forcedHold || inputBusy || (!ignoreMouse && contains(screenPoint: mouse)))
        var hover = forcedHover || (!ignoreMouse && (catHover || contains(screenPoint: mouse)))
        if !hover, !ignoreMouse, expanded, s.isList, edge == .top, ctx != nil,
           let cap = geometry(expanded: false)?.ideal, cap.insetBy(dx: -6, dy: -8).contains(mouse) {
            // 列表展开到猫脚下后，鼠标还停在头顶那颗胶囊原来的位置：不算移开，免得一展开就收、一收又展开
            hover = true
        }
        if hover { hoverUntil = now + min(s.linger, 0.8) }
        var want = wanted
        if let f = forcedExpanded {
            want = f
        } else if s.alwaysExpanded {
            want = true
        } else if hover || inputBusy {
            want = true
            collapseAt = now + s.linger
        } else if now > collapseAt {
            want = false
        }
        wanted = want
        if !want { doneReading() }
        boost = inputBusy ? 2 : ((hover || now < hoverUntil) ? 1 : 0)

        let screen = NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(feet) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        halfScreen = max(visible.height / 2, 160)
        ctx = (head, feet, visible, max(ceiling, head.y), sitTop)
        let sk = s.contentKey + "|\(Int(halfScreen))"
        if sizeCacheFor != sk {
            sizeCacheFor = sk
            sizeCache = [:]
        }
        return true
    }

    /// 不考虑别的气泡时想不想展开
    var wantsExpanded: Bool { wanted }

    /// 点开看的那一条合上了（收起、换看另一条）：看完了
    private func doneReading() {
        guard let r = reading else { return }
        reading = nil
        onRead?(r)
    }
    /// 这个会话的回复框里有没有没发出去的字
    func hasDraft(_ sid: String) -> Bool { currentReplySid == sid && !(input?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }

    /// 列表里展开哪一行：有待批准的优先；否则保持用户点开的那一行
    private func openRow(_ s: BubbleSpec, expanded e: Bool) -> String? {
        guard e, s.isList else { return nil }
        if let a = s.rows.first(where: { $0.isApproval }) { return a.sid }
        if let o = openRow, o != userClosedRow, s.rows.contains(where: { $0.sid == o && $0.hasBody }) { return o }
        return nil
    }

    private func buildKey(_ s: BubbleSpec, expanded e: Bool, open: String?) -> String {
        var k: String = s.contentKey
        k += e ? "+" : "-"
        if let o = open { k += o }
        if e && s.isList { k += "|\(Int(maxListHeight))" }
        k += isDark ? "|d" : "|l"
        if e { k += "|w\(waitingOthers)" } else { k += "|\(s.top.time)\(plainCapsule ? "|p" : "")" }
        return k
    }

    private var isDark: Bool { root.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    private var palette: BubblePalette { BubblePalette(dark: isDark) }

    /// 展开或收起时的大小。没摆出来过的那个状态先在一边量一次，不动现在显示的内容。
    private func size(_ s: BubbleSpec, expanded e: Bool) -> (size: CGSize, radius: CGFloat) {
        let open = openRow(s, expanded: e)
        let k = buildKey(s, expanded: e, open: open)
        if k == builtKey { return (bodySize, radius) }
        if let c = sizeCache[k] { return c }
        let saved = (content, input, sendButton, armButtons, rowViews, hoverRow, bodySize, radius, debugText,
                     currentPermission, currentReplySid, expanded, openRow)
        let savedMore = moreButton, savedPlaces = (replyPlace, morePlace), savedLive = live, savedScroll = listScroll, savedHint = replyHintLabel, savedTimes = shownTimes
        content = nil
        measuring = true
        expanded = e
        openRow = open
        build(s)
        let out = (bodySize, radius)
        content?.removeFromSuperview()
        measuring = false
        (content, input, sendButton, armButtons, rowViews, hoverRow, bodySize, radius, debugText,
         currentPermission, currentReplySid, expanded, openRow) = saved
        moreButton = savedMore
        (replyPlace, morePlace) = savedPlaces
        live = savedLive
        shownTimes = savedTimes
        listScroll = savedScroll
        replyHintLabel = savedHint
        sizeCache[k] = out
        return out
    }

    /// 尾巴中心离气泡左右边至少这么远
    private static func tailMargin(width: CGFloat, radius: CGFloat, expanded: Bool) -> CGFloat {
        min(width / 2, radius + Bubble.tailW / 2 + (expanded ? 7 : 1))
    }

    /// 这个状态下的理想位置。
    /// 单个会话的气泡和小胶囊：在猫头上方，尾巴尖离猫头 6 点；上面放不下、或者猫在屏幕上半部分，翻到猫脚下面。
    /// 多个会话展开的列表：见 placeList。
    func geometry(expanded e: Bool) -> BubbleGeo? {
        guard let s = spec, let c = ctx else { return nil }
        let vf = c.visible.insetBy(dx: 8, dy: 8)
        let listBelow = e && s.isList ? placeList(s, c, vf) : nil
        let (size, rad) = self.size(s, expanded: e)
        var edge = Edge.bottom
        var t = CGPoint(x: c.head.x, y: c.head.y + Bubble.gap)
        var y = t.y + Bubble.tailH
        let fitsBelow = c.feet.y - Bubble.gap - Bubble.tailH - size.height >= vf.minY
        let fitsAbove = y + size.height <= vf.maxY
        if listBelow ?? (fitsBelow && (!fitsAbove || c.feet.y > c.visible.midY)) {
            edge = .top
            t = CGPoint(x: c.feet.x, y: c.feet.y - Bubble.gap)
            y = t.y - Bubble.tailH - size.height
        }
        var x = t.x - size.width / 2
        x = min(max(x, vf.minX), max(vf.maxX - size.width, vf.minX))
        y = min(max(y, vf.minY), max(vf.maxY - size.height, vf.minY))
        let ideal = NSRect(x: x, y: y, width: size.width, height: size.height)
        // 左右挪的时候尾巴沿着底边滑，仍然指着自己的猫；也不挪出屏幕
        let m = Bubble.tailMargin(width: size.width, radius: rad, expanded: e)
        let lo = max(min(t.x - (ideal.maxX - m), 0), min(vf.minX - ideal.minX, 0))
        let hi = min(max(t.x - (ideal.minX + m), 0), max(vf.maxX - ideal.maxX, 0))
        return BubbleGeo(ideal: ideal, tip: t, edge: edge, range: lo...hi, bounds: vf)
    }

    /// 展开的列表放猫脚下（返回 true）还是头顶，并定下它最多多高（maxListHeight）。绝不压到猫，也不伸出屏幕：
    /// 脚下放得下就放脚下；放不下看头顶；两边都放不下就放空地大的那一边，高度缩到那块空地，其余的在列表里滚动。
    private func placeList(_ s: BubbleSpec, _ c: (head: CGPoint, feet: CGPoint, visible: NSRect, ceiling: CGFloat, sitTop: CGFloat), _ vf: NSRect) -> Bool {
        let reserve = Bubble.gap + Bubble.tailH
        let below = c.feet.y - reserve - vf.minY
        let aboveSitting = vf.maxY - reserve - c.sitTop, above = vf.maxY - reserve - c.ceiling
        let kept = maxListHeight
        maxListHeight = halfScreen
        let full = size(s, expanded: true).size.height
        if full <= below { return true }
        if full <= above { return false }
        // 猫正往上跳、头顶一时只剩一条缝，而脚下宽敞些：去脚下
        let goBelow = below > aboveSitting || (above < Bubble.tightList && below > above)
        let room = min(goBelow ? below : above, halfScreen)
        // 取 20 点的整数倍，并且够用就不变：猫头上下动一点时列表不跟着反复重排
        maxListHeight = kept <= room && room < kept + 40 ? kept : max((room / 20).rounded(.down) * 20, min(room, Bubble.tightList))
        return goBelow
    }
    static let tightList: CGFloat = 120

    /// 现在正摆着时长的气泡：时长下一次该变的时刻。没摆出来、上面没写时长时是 nil
    var elapsedNext: Date? {
        guard isVisible, let s = spec else { return nil }
        return (expanded ? s.rows : [s.top]).compactMap { $0.since.map { TaskTitle.nextElapsedChange(since: $0, now: elapsedSeen) } }.min()
    }
    /// 时长是按什么时刻写上去的
    private var elapsedSeen = TaskTitle.clock

    // MARK: 每帧第二步：定下来摆成展开还是收起

    /// crowded = 它自己想展开，但因为挤被收成了小胶囊
    func realize(expanded e: Bool, crowded: Bool, mouse: CGPoint) {
        guard let s = spec, let g = geometry(expanded: e) else { return }
        self.crowded = crowded
        let open = openRow(s, expanded: e)
        if !wanted { userClosedRow = nil }
        var hov: String? = forcedHoverRow
        if hov == nil, e, !ignoreMouse { hov = rowUnder(mouse) }
        let k = buildKey(s, expanded: e, open: open)
        if k != builtKey || e != expanded, !pressing {
            expanded = e
            openRow = open ?? (e ? nil : openRow)     // 被挤成胶囊时记着刚才点开的那一行
            builtKey = k
            build(s)
            sizeCache[k] = (bodySize, radius)
        }
        if e, !live.isEmpty, shownTimes != s.times {
            for v in live { if let r = s.rows.first(where: { $0.sid == v.sid }) { fill(v, r) } }
            shownTimes = s.times
            writeDebug(s)
        }
        if hov != hoverRow {
            hoverRow = hov
            applyHover()
        }
        ideal = g.ideal
        tip = g.tip
        edge = g.edge
    }

    private var tailMargin: CGFloat { Bubble.tailMargin(width: bodySize.width, radius: radius, expanded: expanded) }

    // MARK: 每帧第三步：按最终位置摆放、做动画

    /// tail = 尾巴多长。平时 7 点；实在挤不开、气泡被抬高时尾巴跟着变长，尖端仍然在自己的猫头上。
    /// 返回 true 表示这一帧刚出现（调用方要重新排一下前后顺序）。
    @discardableResult
    func commit(body target: NSRect?, tail: CGFloat = Bubble.tailH, covered: Bool = false, dt: Double) -> Bool {
        guard let target = target, spec != nil else {
            animating = curAlpha > 0
            // 收起：0.12 秒淡出
            if curAlpha > 0 {
                curAlpha = max(0, curAlpha - CGFloat(dt / 0.12))
                panel.alphaValue = (Bubble.hiddenForTest && !stageShown) ? 0 : curAlpha
                if curAlpha <= 0 {
                    panel.orderOut(nil)
                    cur = nil
                    builtKey = ""
                }
            } else if panel.isVisible {
                panel.orderOut(nil)
                cur = nil
            }
            return false
        }
        tailLen = tail
        lastTarget = target
        var appeared = false
        // 被旁边展开的气泡盖住的小胶囊淡出到 0
        let wantAlpha: CGFloat = covered ? 0 : 1
        if cur != nil, edge != shownEdge {
            // 从头顶换到脚下（或反过来）：不从猫身上飞过去，原地消失、在新位置出现
            cur = nil
            curAlpha = 0
            panel.alphaValue = 0
        }
        shownEdge = edge
        if cur == nil || !panel.isVisible {
            // 出现：从尾巴尖稍微放大出来
            var r = target
            if !reduceMotion {
                r = target.insetBy(dx: target.width * 0.02, dy: target.height * 0.02)
                r.origin.y += (edge == .bottom ? -1 : 1) * target.height * 0.02
            }
            cur = r
            curTipX = tip.x
            curTail = tail
            apply()
            panel.orderFrontRegardless()
            appeared = true
        }
        guard var r = cur else { return appeared }
        if reduceMotion || abs(r.midX - target.midX) > 600 || abs(r.midY - target.midY) > 600 {
            r = target
            curTipX = tip.x
            curTail = tail
        } else {
            // 指数平滑，大约 0.2 秒到位；拖动和走路时气泡跟着走
            let a = CGFloat(1 - exp(-dt / 0.055))
            // 尾巴在下面时底边贴着猫，尺寸变化往上长；尾巴在上面时反过来
            let anchorTop = edge == .top
            let curEdgeY = anchorTop ? r.maxY : r.minY
            let tgtEdgeY = anchorTop ? target.maxY : target.minY
            let newEdgeY = curEdgeY + (tgtEdgeY - curEdgeY) * a
            r.size.width += (target.width - r.width) * a
            r.size.height += (target.height - r.height) * a
            r.origin.x += (target.origin.x - r.origin.x) * a
            r.origin.y = anchorTop ? newEdgeY - r.height : newEdgeY
            curTipX += (tip.x - curTipX) * a
            // 尾巴尖钉在猫头上：身体的这条边动到哪，尾巴就长到哪
            curTail = max(Bubble.tailH, anchorTop ? target.maxY + tail - r.maxY : r.minY - (target.minY - tail))
            if abs(r.minX - target.minX) < 0.3, abs(r.minY - target.minY) < 0.3,
               abs(r.width - target.width) < 0.3, abs(r.height - target.height) < 0.3 {
                r = target
                curTipX = tip.x
                curTail = tail
                pinBottom = false
            }
        }
        cur = r
        animating = appeared || r != target || curAlpha != wantAlpha
        if curAlpha != wantAlpha {
            let step = CGFloat(dt / 0.18)
            curAlpha = curAlpha < wantAlpha ? min(wantAlpha, curAlpha + step) : max(wantAlpha, curAlpha - step)
            panel.alphaValue = (Bubble.hiddenForTest && !stageShown) ? 0 : curAlpha
        }
        apply()
        return appeared
    }

    /// 排前后顺序用：要紧的气泡在上面
    func bringToFront() { if panel.isVisible { panel.orderFrontRegardless() } }

    /// 自测用：尾巴尖现在在屏幕上的位置
    var tailTip: CGPoint {
        guard let r = cur else { return .zero }
        return CGPoint(x: curTipX, y: edge == .bottom ? r.minY - curTail : r.maxY + curTail)
    }
    var tailLength: CGFloat { curTail }
    private var lastTarget = NSRect.zero

    private func apply() {
        guard let r = cur else { return }
        let th = (curTail * 2).rounded() / 2
        let frame = NSRect(x: r.minX.rounded(), y: (r.minY - th).rounded(), width: r.width.rounded(), height: (r.height + 2 * th).rounded())
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        let size = frame.size
        let m = tailMargin
        let tx = min(max(curTipX - frame.minX, min(m, size.width / 2)), max(size.width - m, size.width / 2))
        let rad = min(radius, (size.height - 2 * th) / 2)
        let k = "\(size.width)x\(size.height)|\(Int(tx * 2))|\(edge)|\(rad)|\(th)|\(isDark)"
        if k != shapeKey {
            shapeKey = k
            let path = Bubble.path(size: size, radius: rad, tailX: tx, edge: edge, tail: th)
            shapePath = path
            effect.frame = NSRect(origin: .zero, size: size)
            effect.maskImage = NSImage(size: size, flipped: false) { _ in
                NSColor.black.setFill()
                path.fill()
                return true
            }
            chrome.frame = NSRect(origin: .zero, size: size)
            chrome.palette = palette
            chrome.path = path
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            clip.frame = NSRect(x: 0, y: th, width: size.width, height: size.height - 2 * th)
            content?.frame.origin.y = pinBottom && edge == .bottom && expanded ? clip.frame.height - bodySize.height : 0
            clip.layer?.cornerRadius = rad
            CATransaction.commit()
            panel.invalidateShadow()
        }
    }

    /// 圆角矩形加尾巴，一笔画成（没有接缝）。坐标原点在左下。
    static func path(size: NSSize, radius r: CGFloat, tailX tx: CGFloat, edge: Edge, tail th: CGFloat = Bubble.tailH) -> NSBezierPath {
        // 平时是 14 点宽、7 点长的小三角。被抬高时尾巴拉长成楔形：根部 16 点宽，和底边圆滑相接，
        // 两侧略微内凹地收到一个圆头的尖。k 从 0 到 1 在两种形状之间过渡，动画时不跳。
        let k = min(max((th - tailH) / 8, 0), 1)
        let hw = tailW / 2 + (wedgeW - tailW) / 2 * k
        let b = th, t = size.height - th, w = size.width
        let fl = min(4 * k, max(tx - hw - r, 0), max(w - r - tx - hw, 0))      // 根部往两边的圆角
        let tipHalf = 1.6 + 0.5 * k, tipY = 1.4 + 0.3 * k
        func side(_ sgn: CGFloat) -> (root: NSPoint, c1: NSPoint, c2: NSPoint, tip: NSPoint) {
            let root = NSPoint(x: tx + sgn * (hw + fl), y: b), tip = NSPoint(x: tx + sgn * tipHalf, y: tipY)
            // 直线时的两个控制点，和内凹时的两个控制点，按 k 混合
            let l1 = NSPoint(x: root.x + (tip.x - root.x) / 3, y: root.y + (tip.y - root.y) / 3)
            let l2 = NSPoint(x: root.x + (tip.x - root.x) * 2 / 3, y: root.y + (tip.y - root.y) * 2 / 3)
            let v1 = NSPoint(x: tx + sgn * hw * 0.82, y: b), v2 = NSPoint(x: tx + sgn * hw * 0.30, y: b * 0.46)
            return (root, NSPoint(x: l1.x + (v1.x - l1.x) * k, y: l1.y + (v1.y - l1.y) * k),
                    NSPoint(x: l2.x + (v2.x - l2.x) * k, y: l2.y + (v2.y - l2.y) * k), tip)
        }
        let L = side(-1), R = side(1)
        let p = NSBezierPath()
        p.move(to: NSPoint(x: r, y: b))
        p.line(to: L.root)
        p.curve(to: L.tip, controlPoint1: L.c1, controlPoint2: L.c2)
        p.curve(to: R.tip, controlPoint1: NSPoint(x: tx - 0.6, y: 0.2), controlPoint2: NSPoint(x: tx + 0.6, y: 0.2))
        p.curve(to: R.root, controlPoint1: R.c2, controlPoint2: R.c1)
        p.line(to: NSPoint(x: w - r, y: b))
        p.appendArc(from: NSPoint(x: w, y: b), to: NSPoint(x: w, y: b + r), radius: r)
        p.line(to: NSPoint(x: w, y: t - r))
        p.appendArc(from: NSPoint(x: w, y: t), to: NSPoint(x: w - r, y: t), radius: r)
        p.line(to: NSPoint(x: r, y: t))
        p.appendArc(from: NSPoint(x: 0, y: t), to: NSPoint(x: 0, y: t - r), radius: r)
        p.line(to: NSPoint(x: 0, y: b + r))
        p.appendArc(from: NSPoint(x: 0, y: b), to: NSPoint(x: r, y: b), radius: r)
        p.close()
        if edge == .top {
            var tr = AffineTransform(translationByX: 0, byY: size.height)
            tr.scale(x: 1, y: -1)
            p.transform(using: tr)
        }
        return p
    }

    func contains(screenPoint p: CGPoint) -> Bool {
        guard panel.isVisible, curAlpha > 0.05 else { return false }
        let f = panel.frame
        return shapePath.contains(NSPoint(x: p.x - f.minX, y: p.y - f.minY))
    }

    /// 透明的地方（圆角外、尾巴两边）让鼠标穿过去
    func updateMouse(_ mouse: CGPoint) {
        let inside = !ignoreMouse && contains(screenPoint: mouse)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
    }

    private func rowUnder(_ mouse: CGPoint) -> String? {
        guard panel.isVisible, contains(screenPoint: mouse) else { return nil }
        let wp = panel.convertPoint(fromScreen: mouse)
        for (sid, v) in rowViews where v.window != nil {
            if v.bounds.contains(v.convert(wp, from: nil)) { return sid }
        }
        return nil
    }

    /// 鼠标正按在气泡的哪一条上
    private var pressing: Bool { rowViews.contains { $0.view.down } && (Bubble.hiddenForTest || NSEvent.pressedMouseButtons & 1 == 1) }

    private func applyHover() {
        for (sid, v) in rowViews { v.hovered = sid == hoverRow }
    }

    // MARK: 内容

    private func nsColor(_ d: BubbleRow.Dot) -> NSColor {
        switch d {
        case .orange: return palette.need
        case .green: return palette.good
        case .red: return palette.bad
        case .running: return palette.text2
        case .gray, .none: return palette.faint
        }
    }

    private func text(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor? = nil,
                      lines: Int = 1, mode: NSLineBreakMode = .byTruncatingTail) -> NSTextField {
        let l = lines == 1 ? NSTextField(labelWithString: s) : NSTextField(wrappingLabelWithString: s)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color ?? palette.text
        l.maximumNumberOfLines = lines
        l.lineBreakMode = lines == 1 ? mode : .byWordWrapping
        l.cell?.truncatesLastVisibleLine = true
        l.isSelectable = false
        l.drawsBackground = false
        return l
    }

    /// 状态小点；运行中是空心圈
    private func dotView(_ d: BubbleRow.Dot, size: CGFloat = 6) -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        v.wantsLayer = true
        v.layer?.cornerRadius = size / 2
        draw {
            if d == .running {
                v.layer?.borderWidth = 1.2
                v.layer?.borderColor = self.nsColor(d).cgColor
            } else {
                v.layer?.backgroundColor = self.nsColor(d).cgColor
            }
        }
        return v
    }

    /// 自测：真正重建过几次、批准按钮现在能不能点、列表底下有没有渐隐
    private(set) var builds = 0
    var debugBuild: [String: Any] {
        ["builds": builds, "armed": armButtons.allSatisfy { $0.armed }, "maxList": Double(maxListHeight), "fade": listScroll?.fadeBottom ?? false,
         "scrolls": listScroll.map { ($0.documentView?.frame.height ?? 0) > $0.frame.height + 0.5 } ?? false]
    }
    private func build(_ s: BubbleSpec) {
        if !measuring { builds += 1 }
        // 重排（过了一分钟“刚刚”变“1 分钟”、换了深浅色）不能把已经打的字弄丢：记下来，同一个会话的回复框重建后放回去
        let typed = (measuring || input == nil) ? nil : (sid: currentReplySid, text: input!.stringValue, focus: input!.currentEditor() != nil)
        defer {
            if let t = typed, !t.text.isEmpty, let f = input, currentReplySid == t.sid, !measuring {
                f.stringValue = t.text
                if t.focus { f.window?.makeFirstResponder(f) }
                refreshReplyButton()
            }
        }
        // 列表重排（来了新动静、能放的高度变了）时停在原来滚到的地方
        let scrolled = measuring || !expanded || !s.isList ? 0 : (listScroll?.contentView.bounds.minY ?? 0)
        defer {
            if scrolled > 0, let sc = listScroll, let doc = sc.documentView {
                sc.contentView.scroll(to: NSPoint(x: 0, y: min(scrolled, max(doc.frame.height - sc.contentView.bounds.height, 0))))
                sc.reflectScrolledClipView(sc.contentView)
            }
        }
        content?.removeFromSuperview()
        live = []
        listScroll = nil
        input = nil
        sendButton = nil
        replyHintLabel = nil
        moreButton = nil
        commandView = nil
        armButtons = []
        rowViews = []
        hoverRow = nil
        let v = Flipped()
        if !expanded {
            radius = 11
            buildCompact(s, into: v)
        } else if s.isList {
            radius = 12
            buildList(s, into: v)
        } else {
            radius = 12
            buildSingle(s.top, into: v)
        }
        shownTimes = s.times
        if expanded { writeDebug(s) }
        v.frame = NSRect(origin: .zero, size: bodySize)
        clip.addSubview(v)
        content = v
    }

    private func isColored(_ d: BubbleRow.Dot) -> Bool { d == .orange || d == .green || d == .red }

    /// 小胶囊，一行：灰的项目名、粗体的会话名（没有就是任务）、状态或时长；几个会话时右边带个数。
    /// 放不下先截粗体，项目名最多占四成宽
    private func buildCompact(_ s: BubbleSpec, into v: NSView) {
        let h: CGFloat = 22, pad: CGFloat = 9, gap: CGFloat = 6
        let top = s.top
        var x = pad
        if top.dot != .none {
            let d = dotView(top.dot)
            d.frame.origin = NSPoint(x: x, y: (h - 6) / 2)
            v.addSubview(d)
            x += 6 + 5
        }
        let regular = NSFont.systemFont(ofSize: 11.5), medium = NSFont.systemFont(ofSize: 11.5, weight: .medium), semibold = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let corner = top.corner, cornerFont = top.since == nil ? medium : regular
        // 挤得实在让不开：只写状态（在跑的只写时长）
        var project = plainCapsule ? "" : top.project, name = plainCapsule ? "" : top.name
        let cornerW = corner.isEmpty ? 0 : Bubble.textWidth(corner, cornerFont) + (project + name == "" ? 0 : gap)
        let count = "共 \(s.total) 个", countFont = NSFont.systemFont(ofSize: 10.5, weight: .medium), countW = max(Bubble.textWidth(count, countFont) + 12, 15)
        let room = Bubble.capsuleMax - x - pad - cornerW - (s.isList ? countW + 6 : 0)
        if !project.isEmpty { project = Bubble.tailTruncated(project, font: regular, maxWidth: name.isEmpty ? room : floor(room * 0.4)) }
        if !name.isEmpty { name = Bubble.tailTruncated(name, font: semibold, maxWidth: room - (project.isEmpty ? 0 : Bubble.textWidth(project, regular) + gap)) }
        var first = true
        func put(_ t: String, _ weight: NSFont.Weight, _ color: NSColor) {
            if t.isEmpty { return }
            let l = text(t, size: 11.5, weight: weight, color: color)
            l.sizeToFit()
            if !first { x += gap - 4 }                      // 标签自己两边各带 2 点空
            first = false
            l.frame = NSRect(x: x - 2, y: (h - ceil(l.frame.height)) / 2, width: ceil(l.frame.width), height: ceil(l.frame.height))
            v.addSubview(l)
            x += ceil(l.frame.width)
        }
        put(project, .regular, palette.text2)
        put(name, .semibold, palette.text)
        put(corner, top.since == nil ? .medium : .regular, top.since == nil && isColored(top.dot) ? nsColor(top.dot) : palette.text2)
        if !first { x -= 4 }
        debugText = "(" + [project.isEmpty ? "" : "[\(project)]", name, corner.isEmpty ? "" : "‖ \(corner)"].filter { !$0.isEmpty }.joined(separator: " ") + ")"
        if s.isList {
            // 这只猫手上一共几个会话
            debugText += " [\(count)]"
            x += 6
            let n = text(count, size: 10.5, weight: .medium)
            n.alignment = .center
            n.sizeToFit()
            let bw = countW
            let badge = NSView(frame: NSRect(x: x, y: (h - 14) / 2, width: bw, height: 14))
            badge.wantsLayer = true
            badge.layer?.cornerRadius = 7
            badge.layer?.backgroundColor = palette.wash.cgColor
            n.frame = NSRect(x: 0, y: (14 - ceil(n.frame.height)) / 2, width: bw, height: ceil(n.frame.height))
            badge.addSubview(n)
            v.addSubview(badge)
            x += bw - 3
        }
        bodySize = CGSize(width: x + pad, height: h)
    }

    /// 右上角的状态或时长，和 y 那一行（高 h）对齐。返回同一行左边的字最右能到哪
    private func appendCorner(_ r: BubbleRow, into v: NSView, y: CGFloat, h: CGFloat, right: CGFloat) -> (CGFloat, NSTextField?) {
        if r.corner.isEmpty { return (right, nil) }
        let running = r.since != nil
        let l = text(r.corner, size: running ? 11 : 12, weight: running ? .regular : .semibold, color: !running && isColored(r.dot) ? nsColor(r.dot) : palette.text2)
        l.alignment = .right
        let w = ceil(Bubble.textWidth(r.corner, l.font!)) + 4, lh: CGFloat = running ? 14 : 15
        l.frame = NSRect(x: right - w + 2, y: y + (h - lh) / 2 + (running ? 0.5 : 0), width: w, height: lh)
        v.addSubview(l)
        return (right + 2 - w - 8, l)
    }
    private func appendDot(_ r: BubbleRow, into v: NSView, y: CGFloat, h: CGFloat) {
        let d = dotView(r.dot == .none ? .gray : r.dot)
        d.frame.origin = NSPoint(x: Bubble.padX, y: y + (h - 6) / 2)
        v.addSubview(d)
    }
    /// 一行字，放不下截断，鼠标停上去看全文
    private func line(_ t: String, into v: NSView, y: CGFloat, h: CGFloat, to right: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor? = nil) -> NSTextField {
        let l = text(t, size: size, weight: weight, color: color)
        l.toolTip = t
        l.frame = NSRect(x: Bubble.textX - 2, y: y, width: right - Bubble.textX + 2, height: h)
        v.addSubview(l)
        return l
    }

    /// 只有一个会话：项目、会话名、任务、做到哪，下面按需要接内容和按钮。宽度固定，换一句话时气泡不来回变宽窄。
    /// 没有项目时第一行整行不要，粗体顶上来
    private func buildSingle(_ r: BubbleRow, into v: NSView) {
        let padY: CGFloat = 10, right = Bubble.maxWidth - Bubble.padX, x = Bubble.textX
        // 字都放在能点的这一块里：点哪儿都是去这个会话
        let row = clickable(r, NSRect(x: 0, y: 0, width: Bubble.maxWidth, height: 10), into: v)
        row.onClick = { [weak self] in self?.onTerminal?(r.sid) }
        var y = padY, projectLabel: NSTextField?, nameLabel: NSTextField?, taskLabel: NSTextField?, doingLabel: NSTextField?
        let firstH: CGFloat = r.project.isEmpty ? 17 : 15
        let (free, cornerLabel) = appendCorner(r, into: row, y: y, h: firstH, right: right)
        appendDot(r, into: row, y: y, h: firstH)
        if !r.project.isEmpty {
            projectLabel = line(r.project, into: row, y: y, h: 15, to: free, size: 12, weight: .semibold, color: palette.text2)
            y += 15 + 3
        }
        if !r.name.isEmpty {
            let edge = r.project.isEmpty ? free : right
            // 在跑的字常换，固定一行；别的状态长名字可以折成两行
            let l = line(r.name, into: row, y: y, h: 17, to: edge, size: 13, weight: .semibold)
            if r.since == nil, Bubble.textWidth(r.name, l.font!) > edge - x - 2 {
                l.removeFromSuperview()
                let two = text(r.name, size: 13, weight: .semibold, lines: 2)
                two.toolTip = r.name
                two.preferredMaxLayoutWidth = edge - x
                two.frame = NSRect(x: x - 2, y: y, width: edge - x + 4, height: min(ceil(two.sizeThatFits(NSSize(width: edge - x + 4, height: 1000)).height), 34))
                row.addSubview(two)
                nameLabel = two
                y += two.frame.height
            } else { nameLabel = l; y += 17 }
        } else if r.project.isEmpty { y += 17 } else { y -= 3 }
        if !r.task.isEmpty { y += 2; taskLabel = line(r.task, into: row, y: y, h: 16, to: right, size: 12, color: palette.text2); y += 16 }
        if !r.below.isEmpty { y += 2; doingLabel = line(r.below, into: row, y: y, h: 16, to: right, size: 12, color: palette.text2); y += 16 }
        if !r.head.isEmpty {
            y += 7
            let l = text(r.head, size: 12, weight: .semibold, lines: 3)
            l.toolTip = r.head
            l.preferredMaxLayoutWidth = right - x
            let h = min(ceil(l.sizeThatFits(NSSize(width: right - x + 4, height: 1000)).height), 48)
            l.frame = NSRect(x: x - 2, y: y, width: right - x + 4, height: h)
            row.addSubview(l)
            y += h
        }
        if r.since != nil, let n = nameLabel, let t = cornerLabel {
            let l = Live(sid: r.sid, project: projectLabel, name: n, task: taskLabel, doing: doingLabel, time: t, list: false)
            fill(l, r)
            live.append(l)
        }
        if r.canJump, let n = nameLabel {
            appendArrow(r.sid, into: row, at: NSPoint(x: n.frame.maxX - 16, y: n.frame.minY))
            row.beside = n
        }
        y = appendBody(r, into: v, text: row, x: x, y: y, width: right - x)
        // 被这个气泡盖住、同样在等你的还有几个
        if waitingOthers > 0 {
            y += 8
            _ = line("旁边还有 \(waitingOthers) 个在等", into: controlsTop == nil ? row : v, y: y, h: 14, to: right, size: 11, color: palette.text2)
            y += 14
        }
        bodySize = CGSize(width: Bubble.maxWidth, height: y + padY)
        // 下面有批准、回复这些要点准的东西时，能点的一块只到字为止：免得差一点没点中按钮，却跳去了别处
        row.frame.size.height = controlsTop.map { $0 + 4 } ?? bodySize.height
        row.setHighlight(NSRect(x: 5, y: 5, width: Bubble.maxWidth - 10, height: row.frame.height - (controlsTop == nil ? 10 : 5)), radius: 7)
    }

    /// 多个会话：按项目分组，组名只写一次；一次只展开一个
    private func buildList(_ s: BubbleSpec, into v: NSView) {
        // 底下钉着的说明：不展开时超过 5 个要滚动；被它盖住的还有几个在等
        var notes: [String] = []
        let overflow = openRow == nil && s.rows.count > 5
        if overflow { notes.append("共 \(s.rows.count) 个会话，滚动看全") }
        if waitingOthers > 0 { notes.append("旁边还有 \(waitingOthers) 个在等") }
        let w = Bubble.maxWidth, right = Bubble.listRight
        let doc = Flipped()
        var y: CGFloat = 5
        var cuts: [CGFloat] = []            // 可以在这里收住：露出这一行的粗体，灰字不露半截
        for (i, g) in s.groups.enumerated() {
            if i > 0 {
                y += 3
                let line = NSView(frame: NSRect(x: Bubble.textX, y: y, width: right - Bubble.textX, height: 0.5))
                line.wantsLayer = true
                line.layer?.backgroundColor = palette.hairline.cgColor
                doc.addSubview(line)
                y += 3
            }
            if !g.name.isEmpty {
                _ = line(g.name, into: doc, y: y + 4, h: 15, to: right, size: 12, weight: g.other ? .regular : .semibold, color: g.other ? palette.text3 : palette.text2)
                y += 18
            }
            for r in g.rows {
                cuts.append(y + 23)
                let two = !r.line2.isEmpty, rowH = two ? Bubble.rowH : Bubble.rowH1
                let row = clickable(r, NSRect(x: 0, y: y, width: w, height: rowH), into: doc)
                row.setHighlight(NSRect(x: 5, y: 1, width: w - 10, height: rowH - 2), radius: 7)
                let (free, cornerLabel) = appendCorner(r, into: row, y: 5, h: 17, right: right)
                appendDot(r, into: row, y: 5, h: 17)
                let n = line(r.name, into: row, y: 5, h: 17, to: free, size: 13, weight: .semibold)
                let sub = two ? line(r.line2, into: row, y: 23, h: 16, to: right, size: 12, color: palette.text2) : nil
                if r.since != nil, let t = cornerLabel {
                    let l = Live(sid: r.sid, project: nil, name: n, task: sub, doing: nil, time: t, list: true)
                    fill(l, r)
                    live.append(l)
                }
                if r.canJump { appendArrow(r.sid, into: row, at: NSPoint(x: Bubble.listRight + 2, y: 5)) }
                let sid = r.sid, over = r.isOver, opens = r.hasBody && !s.alwaysExpanded
                row.onClick = { [weak self] in
                    guard let self = self else { return }
                    // 下面还有内容的行：点一下原地展开，再点收起。做完的看完就要收走，所以再点一下是去那个会话。
                    // 有要批准的时候一直展开着那一条，别的行展不开，点了直接去
                    let opened = self.openRow == sid
                    if !opens || (opened && over) { self.onTerminal?(sid); return }
                    self.doneReading()
                    self.userClosedRow = opened ? sid : nil
                    self.openRow = opened ? nil : sid
                    self.reading = over ? sid : nil
                    self.builtKey = ""
                }
                y += rowH
                if openRow == r.sid, r.hasBody {
                    y = appendBody(r, into: doc, x: Bubble.textX, y: y - 5, width: right - Bubble.textX) + 8
                }
            }
        }
        y += 5
        // 不展开时最多 5 行，第 6 行只露出粗体那一行并渐隐到完全透明（一眼看得出下面还有，灰字不露半截），
        // 再多就滚动；整体不超过半个屏幕高。
        // 说明行钉在列表下面单独占一行，不跟着滚走；它上面先空 6 点再画分隔线，字离列表至少 12 点，不和露出的半行挨着。
        // 展开着一行、放不下时也写明：高度可能正好停在一行的末尾，光看渐隐看不出下面还有
        if !overflow, y > maxListHeight - (notes.isEmpty ? 0 : 32) { notes.insert("共 \(s.rows.count) 个会话，滚动看全", at: 0) }
        let footGap: CGFloat = 6
        let footH: CGFloat = notes.isEmpty ? 0 : footGap + 26
        var cap = maxListHeight - footH
        if overflow { cap = min(cap, cuts[5]) }
        // 屏幕上放不下这么多行：同样收到“整数行 + 露出下一行的粗体”，不把灰字切成半截
        if y > cap, openRow == nil, let c = cuts.dropFirst().last(where: { $0 <= cap }) { cap = c }
        let h = min(y, max(cap, 1))
        doc.frame = NSRect(x: 0, y: 0, width: w, height: y)
        let scroll = FadeScrollView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = y > h
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = doc
        scroll.autoresizingMask = []
        v.addSubview(scroll)
        listScroll = scroll
        if y > h { scroll.enableFade() }
        if !notes.isEmpty {
            let line = NSView(frame: NSRect(x: 0, y: h + footGap, width: w, height: 0.5))
            line.wantsLayer = true
            line.layer?.backgroundColor = palette.hairline.cgColor
            v.addSubview(line)
            let l = text(notes.joined(separator: " · "), size: 11, color: palette.text2)
            l.frame = NSRect(x: Bubble.textX - 2, y: h + footGap + 6, width: right - Bubble.textX + 4, height: 14)
            v.addSubview(l)
        }
        bodySize = CGSize(width: w, height: h + footH)
    }

    /// 能点的一块。点了有反应的（能去那个会话，或者能展开）鼠标移上去才垫底；右键的菜单两种都有
    private func clickable(_ r: BubbleRow, _ frame: NSRect, into v: NSView) -> RowView {
        let row = RowView(frame: frame), sid = r.sid
        row.sid = sid
        if r.canJump || (r.hasBody && spec?.isList == true) { row.tint = (palette.wash.cgColor, palette.ink(0.16).cgColor) }
        row.onMenu = { [weak self, weak row] ev in
            if let row = row { self?.onRowMenu?(sid, ev, row) }
        }
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.button)
        row.setAccessibilityLabel([r.project, r.name, r.corner].filter { !$0.isEmpty }.joined(separator: "，"))
        v.addSubview(row)
        rowViews.append((sid, row))
        return row
    }

    /// 去那个会话的小箭头，悬停才出现。列表里它在状态右边有自己的位置，平时就空着，所以不盖字、出现时别的字也不动
    private func appendArrow(_ sid: String, into row: RowView, at p: NSPoint) {
        let arrow = IconButton(title: "", target: self, action: #selector(rowArrowClicked(_:)))
        arrow.isBordered = false
        if #available(macOS 11.0, *),
           let img = NSImage(systemSymbolName: "arrow.up.forward", accessibilityDescription: "去这个会话")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)) {
            arrow.image = img
            arrow.imagePosition = .imageOnly
            arrow.contentTintColor = palette.text
        } else {
            arrow.title = "↗"
        }
        arrow.toolTip = "去这个会话"
        arrow.identifier = NSUserInterfaceItemIdentifier(sid)
        arrow.frame = NSRect(x: p.x, y: p.y, width: 16, height: 17)
        arrow.isHidden = true
        row.addSubview(arrow)
        row.arrow = arrow
    }

    private weak var commandView: NSTextView?
    /// 自测用：命令区一行一行实际显示成什么、复制出来是什么（写进单独的剪贴板，不碰系统的）
    var debugCommand: [String: Any] {
        guard let tv = commandView, let m = tv.layoutManager, let c = tv.textContainer else { return [:] }
        var lines: [String] = [], widest: CGFloat = 0
        m.ensureLayout(for: c)
        m.enumerateLineFragments(forGlyphRange: m.glyphRange(for: c)) { _, used, _, g, _ in
            lines.append((tv.string as NSString).substring(with: m.characterRange(forGlyphRange: g, actualGlyphRange: nil)))
            widest = max(widest, used.maxX)
        }
        let old = tv.selectedRange(), pb = NSPasteboard(name: NSPasteboard.Name("catpets.selftest.\(getpid())"))
        tv.selectAll(nil)
        pb.declareTypes(tv.writablePasteboardTypes, owner: nil)
        let wrote = tv.writeSelection(to: pb, types: tv.writablePasteboardTypes)      // 和按 ⌘C 走的是同一条路
        let copied = pb.string(forType: .string) ?? ""
        pb.releaseGlobally()
        tv.setSelectedRange(old)
        return ["text": tv.string, "lines": lines, "copied": copied, "wrote": wrote, "height": Double(tv.frame.height), "visible": Double(tv.enclosingScrollView?.frame.height ?? 0), "widest": Double(widest), "room": Double(c.size.width)]
    }

    /// 自测用：把按下、抬起两个事件交给气泡的窗口，和真的点一下走同一条路。返回点到了什么。
    /// 批准那一排按钮不给点：放行只能是用户自己点的。nth = 连着点的第几下
    func debugClick(on word: String?, at p: CGPoint?, down: Bool, up: Bool, nth: Int = 1) -> [String: Any] {
        guard isVisible || Bubble.hiddenForTest, let c = content else { return ["error": "没有气泡"] }
        func find(_ v: NSView) -> NSView? {
            if v.isHidden { return nil }
            if let w = word, (v as? NSTextField)?.stringValue.hasPrefix(w) == true || (v as? NSButton)?.title == w || (v as? NSButton)?.toolTip == w { return v }
            for s in v.subviews { if let f = find(s) { return f } }
            return nil
        }
        let spot: NSPoint
        if let p = p { spot = c.convert(p, to: nil) } else {
            guard let v = find(c) else { return ["error": "没有写着这个的"] }
            spot = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
        }
        let hit = root.hitTest(spot)
        if let h = hit, armButtons.contains(where: { $0 === h }) { return ["error": "批准这一排不给点"] }
        if hit?.needsPanelToBecomeKey == true { return ["error": "输入框不点：会抢走键盘"] }
        func event(_ t: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: t, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: nth, pressure: t == .leftMouseDown ? 1 : 0)
        }
        // 按钮按下后自己等着抬起：先把抬起排进队里
        let waits = hit is NSControl
        if up, down, waits, let e = event(.leftMouseUp) { NSApp.postEvent(e, atStart: false) }
        if down, let e = event(.leftMouseDown) { panel.sendEvent(e) }
        if up, !(down && waits), let e = event(.leftMouseUp) { panel.sendEvent(e) }
        let key = panel.isKeyWindow
        if key { panel.orderOut(nil); panel.orderFrontRegardless() }      // 自测不能占着用户的键盘
        return ["hit": hit.map { String(describing: type(of: $0)) } ?? "", "key": key, "size": [Double(bodySize.width), Double(bodySize.height)]]
    }

    /// 自测用：列表每一行里各段字、小点、箭头的位置（相对那一行），和现在写着什么
    var debugRows: [[String: Any]] {
        guard let s = spec else { return [] }
        return s.groups.flatMap { g in g.rows.map { r in
            var o: [String: Any] = ["sid": r.sid, "project": r.project, "group": r.group, "groupTitle": g.name, "name": r.name, "task": r.task, "doing": r.doing, "status": r.status,
                                    "time": r.time, "head": r.head, "line2": r.line2, "canJump": r.canJump, "dot": "\(r.dot)"]
            if case .go(_, let t) = r.body { o["button"] = t }
            if case .reply(let can, _) = r.body { o["reply"] = can }
            if let v = rowViews.first(where: { $0.sid == r.sid })?.view {
                func box(_ x: NSView) -> [Double] { [Double(x.frame.minX), Double(x.frame.minY), Double(x.frame.width), Double(x.frame.height)] }
                o["texts"] = v.subviews.compactMap { $0 as? NSTextField }.map { ["text": $0.stringValue, "frame": box($0)] as [String: Any] }
                if let a = v.arrow { o["arrow"] = box(a); o["arrowShown"] = !a.isHidden }
            }
            return o
        } }
    }
    /// 自测用：展开的单条气泡里每段字的下边离气泡底边多远（长出项目那一行时应该不变）
    var debugFromBottom: [String: Double] {
        guard let c = content, let r = cur else { return [:] }
        var out: [String: Double] = [:]
        for l in (c.subviews + rowViews.flatMap { $0.view.subviews }).compactMap({ $0 as? NSTextField }) where !l.stringValue.isEmpty {
            out[l.stringValue] = Double((r.height - (l.convert(l.bounds, to: c).maxY + c.frame.minY)).rounded())
        }
        return out
    }

    /// 刚排好的内容里，从哪往下是批准、回复这些要点准的；没有就是 nil
    private var controlsTop: CGFloat?
    /// 批准区或回复框。返回接下去的 y。text：几行字放在哪一块里（只有一个会话时放进能点的那块）
    private func appendBody(_ r: BubbleRow, into v: NSView, text words: NSView? = nil, x padX: CGFloat, y y0: CGFloat, width innerW: CGFloat) -> CGFloat {
        var y = y0
        controlsTop = nil
        switch r.body {
        case .none:
            break

        case .go(let lines, let title):
            if lines.isEmpty, title.isEmpty { break }
            y += 7
            for t in lines {
                let l = text(t, size: 12, lines: 2)
                l.toolTip = t
                l.preferredMaxLayoutWidth = innerW
                let h = min(ceil(l.sizeThatFits(NSSize(width: innerW, height: 1000)).height), 32)
                l.frame = NSRect(x: padX - 2, y: y, width: innerW + 4, height: h)
                (words ?? v).addSubview(l)
                y += h + 1
            }
            if title.isEmpty { break }
            if !lines.isEmpty { y += 7 }
            let b = PillButton(title: title, target: self, action: #selector(goClicked(_:)))
            b.isBordered = false
            b.palette = palette
            b.font = NSFont.systemFont(ofSize: 12)
            b.identifier = NSUserInterfaceItemIdentifier(r.sid)
            b.frame = NSRect(x: padX, y: y, width: b.intrinsicContentSize.width, height: 24)
            (words ?? v).addSubview(b)
            y += 24

        case .approval(let id, let note, let detail, let more):
            currentPermission = id
            controlsTop = y
            y += 8
            if !note.isEmpty {
                // 命令自带的说明，原文。它是 Claude 写的，所以不放进标题，完整命令紧跟在下面
                let l = text(note, size: 12, lines: 4)
                l.toolTip = note
                l.preferredMaxLayoutWidth = innerW
                let h = min(ceil(l.sizeThatFits(NSSize(width: innerW, height: 1000)).height), 64)
                l.frame = NSRect(x: padX - 2, y: y, width: innerW + 4, height: h)
                v.addSubview(l)
                y += h + 4
            }
            // 命令区：完整内容，自动换行，超过约 7 行固定高度可滚动
            let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
            let block = NSView()
            block.wantsLayer = true
            block.layer?.cornerRadius = 6
            block.layer?.backgroundColor = palette.wash.cgColor
            let insetX: CGFloat = 8, insetY: CGFloat = 6
            // 在哪折行见 CommandBox
            let wrap = NSMutableParagraphStyle()
            wrap.lineBreakMode = .byCharWrapping
            let cmd = NSAttributedString(string: detail, attributes: [.font: font, .foregroundColor: palette.text, .paragraphStyle: wrap])
            let storage = NSTextStorage(attributedString: cmd), manager = NSLayoutManager(), box = CommandBox(cmd, width: innerW - 2 * (insetX - 5))
            storage.addLayoutManager(manager)
            manager.addTextContainer(box)
            manager.ensureLayout(for: box)
            let bound = manager.usedRect(for: box)
            let lineH = ceil(font.ascender - font.descender + font.leading) + 1
            let fullH = ceil(bound.height) + 2 * insetY + 2
            // 放不下时露出半行，一眼看得出下面还有，并在按钮行左边写明总行数
            let overflow = fullH > lineH * 8 + 2 * insetY
            let blockH = overflow ? floor(lineH * 7.5) + insetY : fullH
            block.frame = NSRect(x: padX, y: y, width: innerW, height: blockH)
            let scroll = FadeScrollView(frame: block.bounds)
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = false
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            let tv = CommandView(frame: NSRect(x: 0, y: 0, width: innerW, height: blockH), textContainer: box)
            tv.storage = storage
            tv.maxSize = NSSize(width: innerW, height: 10_000_000)
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.font = font
            tv.textColor = palette.text
            tv.textContainerInset = NSSize(width: insetX - 5, height: insetY)
            tv.isVerticallyResizable = true
            tv.isHorizontallyResizable = false
            tv.autoresizingMask = [.width]
            tv.textContainer?.widthTracksTextView = true
            commandView = tv
            scroll.documentView = tv
            block.addSubview(scroll)
            v.addSubview(block)
            // 放不下时上下两头按滚动位置渐隐：下面还有内容底部渐隐，滚到底消失；不在顶部时顶端也渐隐
            if overflow {
                tv.layoutManager?.ensureLayout(for: tv.textContainer!)
                tv.sizeToFit()
                scroll.enableFade()
            }
            y += blockH

            // 说明单独一行，在命令区下面、按钮上面
            var hints: [String] = []
            if overflow { hints.append("内容较长，滚动看全") }
            if more > 0 { hints.append("后面还有 \(more) 个") }
            if !hints.isEmpty {
                y += 6
                let note = text(hints.joined(separator: " · "), size: 11, color: palette.text2)
                note.frame = NSRect(x: padX - 2, y: y, width: innerW + 4, height: 14)
                v.addSubview(note)
                y += 14
            }
            y += 10

            // 按钮行：“拒绝”“批准”靠右，主按钮在最右；“⋯”（里面有拒绝并停止这种重操作）单独放最左，不和“批准”挨着
            let allow = PillButton(title: "批准", target: self, action: #selector(allowClicked))
            allow.primary = true
            let deny = PillButton(title: "拒绝", target: self, action: #selector(denyClicked))
            let moreB = PillButton(title: "⋯", target: self, action: #selector(moreClicked(_:)))
            moreB.identifier = NSUserInterfaceItemIdentifier(r.sid)
            var x = padX + innerW
            for b in [allow, deny, moreB] {
                b.isBordered = false
                b.palette = palette
                b.font = NSFont.systemFont(ofSize: 12, weight: b.primary ? .semibold : .regular)
                let sz = b.intrinsicContentSize
                x -= sz.width
                b.frame = NSRect(x: b === moreB ? padX : x, y: y, width: sz.width, height: 24)
                v.addSubview(b)
                x -= 6
            }
            morePlace = r.place
            moreB.toolTip = "更多：拒绝并停止" + (r.canJump ? "、" + r.place.title() : "")
            moreB.tag = r.canJump ? 1 : 0
            moreButton = moreB
            y += 24
            // 刚弹出来的一瞬间不接受点击，免得本来要点别处的一下落在“批准”上
            armButtons = [allow, deny, moreB]
            for b in armButtons { b.armed = false }
            // 认“第几次重建”，不认内容：别的会话的字就地换了，这排按钮还是同一排，照样要解锁
            let k = builds
            if !measuring { DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                guard let self = self, self.builds == k else { return }
                for b in self.armButtons { b.armed = true }
            } }

        case .reply(let can, let points):
            currentReplySid = can ? r.sid : nil
            if !points.isEmpty { y += 7 }
            for p in points {
                // 只有一条时可以折成两行；两条时各占一行
                let l = text(p, size: 12, lines: points.count == 1 ? 2 : 1)
                l.toolTip = p
                l.preferredMaxLayoutWidth = innerW
                let h = points.count == 1 ? min(ceil(l.sizeThatFits(NSSize(width: innerW, height: 1000)).height), 32) : 16
                l.frame = NSRect(x: padX - 2, y: y, width: innerW + 4, height: h)
                (words ?? v).addSubview(l)
                y += h
            }
            if can {
                controlsTop = y
                y += 9
                // 输入框和按钮都自己画：系统的在深色外观下占位字和禁用态太暗，看不清。
                // 第一行输入框；第二行左边是短提示，右边是按钮：没字时“去终端回复”，有字时“复制并去终端”（在 Claude 桌面应用里的写“去 Claude”）。
                // 这里不把话送进会话：只在点按钮时把字放进剪贴板、切到那个会话，由你自己粘贴回车。
                let font12 = NSFont.systemFont(ofSize: 12)
                replyPlace = r.place
                let btnW = ceil(Bubble.textWidth("复制并" + r.place.title(), font12)) + 22
                let send = PillButton(title: r.place.title("回复"), target: self, action: #selector(sendClicked))
                send.isBordered = false
                send.font = font12
                send.palette = palette
                send.toolTip = "把框里的字放进剪贴板，再切到这个会话。粘贴、回车由你来"
                send.frame = NSRect(x: padX + innerW - btnW, y: y + 24 + 6, width: btnW, height: 24)
                let hint = text("", size: 11, color: palette.text2)
                hint.frame = NSRect(x: padX, y: y + 24 + 6 + 5, width: innerW - btnW - 8, height: 14)
                hint.lineBreakMode = .byTruncatingTail
                v.addSubview(hint)
                replyHintLabel = hint
                let box = Flipped(frame: NSRect(x: padX, y: y, width: innerW, height: 24))
                box.wantsLayer = true
                box.layer?.cornerRadius = 7
                box.layer?.backgroundColor = palette.wash.cgColor
                box.layer?.borderWidth = 0.5
                box.layer?.borderColor = palette.ink(0.16).cgColor
                let font = NSFont.systemFont(ofSize: 12)
                let field = NSTextField(frame: NSRect(x: 7, y: 4, width: box.frame.width - 14, height: 16))
                field.isBordered = false
                field.isBezeled = false
                field.drawsBackground = false
                field.font = font
                field.textColor = palette.text
                field.placeholderAttributedString = NSAttributedString(string: "回一句…",
                    attributes: [.font: font, .foregroundColor: palette.placeholder])
                field.cell?.usesSingleLineMode = true
                field.cell?.isScrollable = true
                field.cell?.lineBreakMode = .byTruncatingTail
                field.focusRingType = .none
                field.target = self
                field.action = #selector(sendClicked)      // 回车
                field.delegate = self
                box.addSubview(field)
                v.addSubview(box)
                v.addSubview(send)
                input = field
                sendButton = send
                y += 24 + 6 + 24
                refreshReplyButton()
            }
        }
        return y
    }

    func controlTextDidChange(_ obj: Notification) {
        refreshReplyButton()
    }

    /// 按钮的字和提示跟着输入框、最近一次点击的结果走
    private func refreshReplyButton() {
        let has = !(input?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        sendButton?.title = has ? "复制并" + replyPlace.title() : replyPlace.title("回复")
        sendButton?.primary = has
        sendButton?.needsDisplay = true
        var shown = ""
        if let h = replyHint {
            if h.sid == currentReplySid, CACurrentMediaTime() < h.until { shown = h.text } else { replyHint = nil }
        }
        replyHintLabel?.stringValue = shown
    }

    // MARK: 量字

    static func textWidth(_ s: String, _ font: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }

    /// 放不下就截掉后面：“把登录页的验证码改成…”
    static func tailTruncated(_ s: String, font: NSFont, maxWidth: CGFloat) -> String {
        if textWidth(s, font) <= maxWidth { return s }
        var t = s
        while t.count > 1, textWidth(t + "…", font) > maxWidth { t.removeLast() }
        while let l = t.last, l == " " { t.removeLast() }
        return t + "…"
    }

    // MARK: 点击（批准只可能从这里发出）

    private var buttonsArmed: Bool { armButtons.first?.armed ?? false }
    @objc private func allowClicked() { if buttonsArmed { onDecision?(currentPermission, .allow) } }
    @objc private func denyClicked() { if buttonsArmed { onDecision?(currentPermission, .deny) } }
    @objc private func denyStopClicked() { onDecision?(currentPermission, .denyStop) }
    @objc private func terminalFromMenu(_ sender: NSMenuItem) {
        if let sid = sender.representedObject as? String { onTerminal?(sid) }
    }
    @objc private func goClicked(_ sender: NSButton) {
        if let sid = sender.identifier?.rawValue { onTerminal?(sid) }
    }
    @objc private func rowArrowClicked(_ sender: NSButton) {
        if let sid = sender.identifier?.rawValue { onTerminal?(sid) }
    }
    @objc private func moreClicked(_ sender: NSButton) {
        guard buttonsArmed else { return }
        moreMenu(for: sender).popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }
    private func moreMenu(for sender: NSButton) -> NSMenu {
        let m = NSMenu()
        let a = NSMenuItem(title: "拒绝并停止", action: #selector(denyStopClicked), keyEquivalent: "")
        a.target = self
        let b = NSMenuItem(title: morePlace.title(), action: #selector(terminalFromMenu(_:)), keyEquivalent: "")
        b.target = self
        b.representedObject = sender.identifier?.rawValue
        m.addItem(a)
        if sender.tag == 1 { m.addItem(.separator()); m.addItem(b) }       // 没有地方可去的就不放这一条
        return m
    }
    /// 自测（真截屏用）：把“⋯”的真菜单弹出来，seconds 秒后自己收起。只是弹出来给人看，不替任何人选里面的项。
    func debugPopMore(seconds: Double) -> Bool {
        guard isVisible, let b = moreButton, b.window != nil else { return false }
        let m = moreMenu(for: b)
        let t = Timer(timeInterval: max(seconds, 0.5), repeats: false) { _ in m.cancelTrackingWithoutAnimation() }
        RunLoop.main.add(t, forMode: .common)
        DispatchQueue.main.async { m.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b) }
        return true
    }
    @objc private func sendClicked() {
        guard let f = input, let sid = currentReplySid else { return }
        let t = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = onReply?(sid, t) ?? ReplyOutcome()
        var hint = ""
        if r.wentToTerminal {
            if r.copied { f.stringValue = ""; hint = "已复制，粘贴后回车" }
        } else {
            // 窗口没找到：字留在框里，如实说
            hint = r.copied ? "已复制，但没找到它的窗口" : "没找到这个会话的窗口"
        }
        replyHint = hint.isEmpty ? nil : (sid, hint, CACurrentMediaTime() + Bubble.hintTime)
        collapseAt = max(collapseAt, CACurrentMediaTime() + Bubble.hintTime)      // 提示还在时别急着收成胶囊
        refreshReplyButton()
        DispatchQueue.main.asyncAfter(deadline: .now() + Bubble.hintTime + 0.1) { [weak self] in self?.refreshReplyButton() }
    }
}

extension NSBezierPath {
    /// 转成 CGPath（系统自带的 cgPath 要 macOS 14，这里自己转以兼容旧系统）
    var asCGPath: CGPath {
        let path = CGMutablePath()
        var pts = [NSPoint](repeating: .zero, count: 3)
        for i in 0..<elementCount {
            switch element(at: i, associatedPoints: &pts) {
            case .moveTo: path.move(to: pts[0])
            case .lineTo: path.addLine(to: pts[0])
            case .curveTo, .cubicCurveTo: path.addCurve(to: pts[2], control1: pts[0], control2: pts[1])
            case .quadraticCurveTo: path.addQuadCurve(to: pts[1], control: pts[0])
            case .closePath: path.closeSubpath()
            @unknown default: break
            }
        }
        return path
    }
}
