import AppKit

/// 第一次打开、桌面上一只宠物都没有时的欢迎窗口。三件事，每件都能不做。
/// 这里什么都不会自己发生：放示例宠物、连 Claude Code 都要用户点了才做。
final class WelcomeWindow: NSObject, NSWindowDelegate {
    static let width: CGFloat = 520
    let window: PlainWindow
    private let debug = ProcessInfo.processInfo.environment["CATPETS_DEBUG"] == "1"

    /// 放一只示例宠物；返回出错的话（nil = 放好了）
    var onSample: (() -> String?)?
    var onAddPet: (() -> Void)?
    /// 这一版应用带没带制作工具；没带就不出现“用自己的照片做一只”
    var canAddPet = true
    /// 连上 Claude Code；回调里给 (成功, 一句话)
    var onConnect: ((@escaping (Bool, String) -> Void) -> Void)?
    var onClosed: (() -> Void)?
    /// 现在是不是已经连上了、已经有宠物了（每次重画时问）
    var connected: (() -> Bool)?
    var hasPets: (() -> Bool)?
    var sampleImage: (() -> NSImage?)?

    private var sampleNote = ""
    private var connectNote = ""
    private var connectFailed = false
    private var busy = false

    override init() {
        window = PlainWindow(contentRect: NSRect(x: 0, y: 0, width: WelcomeWindow.width, height: 400),
                             styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init()
        window.title = "欢迎"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
    }

    func show() {
        rebuild()
        if debug { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { onClosed?() }

    private final class Card: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
            NSColor.controlBackgroundColor.setFill()
            p.fill()
            NSColor.separatorColor.setStroke()
            p.lineWidth = 1
            p.stroke()
        }
    }

    private func card(icon: NSView, title: String, text: String, note: String, noteColor: NSColor, action: NSView) -> NSView {
        let inner = WelcomeWindow.width - 48
        let textW = inner - 28 - 44 - 14 - 110
        var lines: [NSView] = [UI.label(title, size: 14, weight: .semibold), UI.label(text, size: 12, color: .secondaryLabelColor, width: textW)]
        if !note.isEmpty { lines.append(UI.label(note, size: 12, color: noteColor, width: textW)) }
        let col = UI.vstack(lines, spacing: 4)
        let row = UI.hstack([icon, col, UI.spring(), action], spacing: 14)
        let c = Card()
        c.translatesAutoresizingMaskIntoConstraints = false
        c.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 14), row.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: c.topAnchor, constant: 13), row.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -13),
            c.widthAnchor.constraint(equalToConstant: inner),
        ])
        return c
    }

    private func symbol(_ name: String, fallback: String) -> NSView {
        if #available(macOS 11.0, *), let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
            let v = NSImageView(image: img)
            v.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 24, weight: .regular)
            v.contentTintColor = .controlAccentColor
            return UI.fixed(v, width: 44, height: 44)
        }
        let l = UI.label(fallback, size: 26)
        l.alignment = .center
        return UI.fixed(l, width: 44, height: 44)
    }

    private func done(_ s: String) -> NSView {
        let l = UI.label("✓ " + s, size: 12, weight: .medium, color: UI.doneText)
        l.alignment = .right
        return UI.fixed(l, width: 110)
    }

    func rebuild() {
        let inner = WelcomeWindow.width - 48
        let has = hasPets?() ?? false, linked = connected?() ?? false

        let sampleIcon: NSView = sampleImage?().map { PictureView(image: $0, width: 44, height: 44, fill: false) } ?? symbol("pawprint.fill", fallback: "🐾")
        let sampleAction: NSView = !sampleNote.isEmpty && has ? done("在桌面上了")
            : UI.fixed(UI.button("放上桌面") { [weak self] in self?.doSample() }, width: 110)
        let addAction = UI.fixed(UI.button("开始…") { [weak self] in self?.onAddPet?() }, width: 110)
        let connectButton = UI.button("连上") { [weak self] in self?.doConnect() }
        connectButton.isEnabled = !busy
        let connectAction: NSView = linked ? done("已经连上") : UI.fixed(connectButton, width: 110)

        var rows: [NSView] = [
            UI.label("欢迎用\(appDisplayName)", size: 20, weight: .semibold),
            UI.label(has ? "宠物已经在桌面上了。剩下的想做哪件做哪件，也可以以后再说。" : "桌面上还没有宠物。下面\(canAddPet ? "三" : "两")件事，想做哪件做哪件，都可以以后再说。",
                     size: 13, color: .secondaryLabelColor, width: inner),
            UI.fixed(NSView(), height: 2),
            card(icon: sampleIcon, title: "先放一只示例宠物", text: "一只 Q 版小猫，马上就能看到。它只有待机和打招呼两个动作。",
                 note: sampleNote, noteColor: has ? UI.doneText : UI.red, action: sampleAction),
        ]
        if canAddPet {
            rows.append(card(icon: symbol("photo.on.rectangle", fallback: "🖼"), title: "用自己的照片做一只", text: "放几张你家猫或狗的照片，由你自己的 Claude Code 或 Codex 照着画（照片会经它们发给各自的服务商）。",
                 note: "", noteColor: .secondaryLabelColor, action: addAction))
        }
        rows += [
            card(icon: symbol("link", fallback: "🔗"), title: "连上 Claude Code",
                 text: "连上后，Claude Code 在干活、等你批准、做完了，宠物都会告诉你。会往 ~/.claude/settings.json 里加几条配置，改之前先备份，以后随时能在菜单里移除。",
                 note: connectNote, noteColor: connectFailed ? UI.red : UI.doneText, action: connectAction),
            UI.fixed(NSView(), height: 2),
            {
                let row = UI.hstack([UI.label("以后想做，点菜单栏上的爪印。", size: 12, color: UI.readable), UI.spring(),
                                     UI.button(has || linked ? "好了" : "以后再说", primary: true) { [weak self] in self?.window.performClose(nil) }], spacing: 10)
                row.widthAnchor.constraint(equalToConstant: inner).isActive = true
                return row
            }(),
        ]
        let v = UI.vstack(rows, spacing: 12)

        let box = BackgroundView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 24), v.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -24),
            v.topAnchor.constraint(equalTo: box.topAnchor, constant: 22), v.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -18),
            box.widthAnchor.constraint(equalToConstant: WelcomeWindow.width),
        ])
        let top = window.frame.maxY, left = window.frame.minX
        window.contentView = box
        box.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width: WelcomeWindow.width, height: box.fittingSize.height))
        window.setFrameTopLeftPoint(NSPoint(x: left, y: top))
    }

    func doSample() {
        if let err = onSample?() { sampleNote = err } else { sampleNote = "已经放到屏幕右下角了。" }
        rebuild()
    }

    func doConnect() {
        guard let go = onConnect, !busy else { return }
        busy = true
        rebuild()
        go { [weak self] ok, text in
            guard let self = self else { return }
            self.busy = false
            self.connectFailed = !ok
            self.connectNote = ok ? "连上了，新开的会话自动生效。" : text
            self.rebuild()
        }
    }
}
