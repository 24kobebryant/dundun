import AppKit

/// “导入 GPT 宠物”窗口：选一份 → 看一眼 → 导入（已经有同一只时问替换还是取消）
final class ImportWindow: NSObject {
    static let width: CGFloat = 460
    enum Stage { case pick, busy, ready, failed, done }
    struct Clash { var replace: [ImportedPet] = []; var renamed = ""; var notice = "" }

    let window: PlainWindow
    var onCheck: ((CodexPet) -> (CodexPet, Clash))?
    var onInstall: ((CodexPet, [ImportedPet]) -> String?)?
    private let debug = ProcessInfo.processInfo.environment["CATPETS_DEBUG"] == "1"
    private(set) var stage = Stage.pick
    private var pet: CodexPet?
    private var clash = Clash()
    private var error = ""
    private var turn = 0

    override init() {
        window = PlainWindow(contentRect: NSRect(x: 0, y: 0, width: ImportWindow.width, height: 260), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init()
        window.title = "导入 GPT 宠物"
        window.isReleasedWhenClosed = false
        window.center()
    }

    func show() {
        if stage != .busy { reset() }
        if debug { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func reset() { turn += 1; stage = .pick; pet = nil; clash = Clash(); error = ""; rebuild() }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true
        p.allowsMultipleSelection = false
        p.showsHiddenFiles = true
        p.allowedFileTypes = ["zip", "json"]
        p.prompt = "选这个"
        p.message = "选一只宠物的文件夹、里面的 pet.json，或者 zip 压缩包"
        p.beginSheetModal(for: window) { [weak self] r in if r == .OK, let u = p.url { self?.load(u) } }
    }

    /// 读和查都在后台；中途关窗或重选，晚到的结果不要
    func load(_ url: URL) {
        turn += 1
        let t = turn
        stage = .busy
        rebuild()
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try CodexPet.make(try CodexSource.read(url)) }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.turn == t else { return }
                switch r {
                case .success(let p):
                    (self.pet, self.clash) = self.onCheck?(p) ?? (p, Clash())
                    self.stage = .ready
                case .failure(let e):
                    self.fail((e as? ImportError)?.text ?? "这个包读不了。")
                }
                self.rebuild()
            }
        }
    }

    private func fail(_ s: String) { error = s; stage = .failed; pet = nil }

    func install() {
        guard stage == .ready, let p = pet else { return }
        // 从看到装之间素材文件夹可能变了：重新查一遍，和刚才说的不一样就先给主人看新的情况
        if let (q, c) = onCheck?(p), Set(c.replace.map { $0.id }) != Set(clash.replace.map { $0.id }) || q.name != p.name { pet = q; clash = c; rebuild(); return }
        if let e = onInstall?(p, clash.replace) { fail(e) } else { stage = .done }
        rebuild()
    }

    private func rebuild() {
        let inner = ImportWindow.width - 48
        var rows: [NSView] = []
        func buttons(_ v: [NSView]) -> NSView {
            let r = UI.hstack([UI.spring()] + v, spacing: 10)
            r.widthAnchor.constraint(equalToConstant: inner).isActive = true
            return r
        }
        let close = { [weak self] in self?.window.performClose(nil); return }
        let rule = UI.label("请只导入你自己做的，或作者允许使用的宠物。", size: 12, color: UI.readable, width: inner)
        switch stage {
        case .pick:
            rows = [UI.label("把 GPT（Codex）里的自定义宠物放到桌面上", size: 15, weight: .semibold, width: inner),
                    UI.label("选这只宠物的文件夹、里面的 pet.json，或者 zip 压缩包。会拷一份到\(appDisplayName)里，原来的文件不动。", width: inner),
                    UI.label("Codex 的宠物一般在 ~/.codex/pets 里：打开选择窗口后按 ⌘⇧G，输入这个位置。", size: 12, color: UI.readable, width: inner),
                    rule, UI.fixed(NSView(), height: 2),
                    buttons([UI.button("取消", close), UI.button("选择…", primary: true) { [weak self] in self?.choose() }])]
        case .busy:
            rows = [UI.label("正在检查…", size: 15, weight: .semibold), UI.label("看看文件齐不齐、图对不对。", color: UI.readable, width: inner)]
        case .failed:
            rows = [UI.label("没有导入", size: 15, weight: .semibold), UI.label(error, color: UI.red, width: inner),
                    UI.label("桌面上的宠物没有变。", size: 12, color: UI.readable, width: inner), UI.fixed(NSView(), height: 2),
                    buttons([UI.button("关闭", close), UI.button("重新选…", primary: true) { [weak self] in self?.choose() }])]
        case .ready, .done:
            guard let p = pet else { return }
            let pic = PictureView(image: p.thumb, width: 96, height: 104, fill: false)
            pic.checker = true
            let w = inner - 96 - 16, lacks = Lacks.all(have: p.states, listed: [])
            var col: [NSView] = [UI.label(p.name, size: 15, weight: .semibold, width: w)]
            if stage == .done {
                col.append(UI.label("已经在桌面上了。", color: UI.doneText, width: w))
                col.append(UI.label("不想要了，在菜单“宠物 → 删除宠物”里删。", size: 12, color: UI.readable, width: w))
            } else {
                if !p.about.isEmpty { col.append(UI.label(Lacks.clean(p.about, max: 80), size: 12, color: UI.readable, width: w)) }
                col.append(UI.label("动作：" + Lacks.made(p.states.subtracting(["review"])), size: 12, width: w))        // 它的 review 应用播不到
                let how = Lacks.fallback(have: p.states, lacks: lacks)
                if !how.isEmpty { col.append(UI.label("有些动作是空的：" + how, size: 12, weight: .medium, width: w)) }
            }
            rows = [UI.hstack([pic, UI.vstack(col, spacing: 5)], spacing: 16, align: .top)]
            if stage == .done {
                rows += [UI.fixed(NSView(), height: 2), buttons([UI.button("再导入一只…") { [weak self] in self?.reset() }, UI.button("好了", primary: true, close)])]
            } else {
                if !clash.notice.isEmpty { rows.append(UI.label(clash.notice, weight: .medium, width: inner)) }
                rows += [rule, UI.fixed(NSView(), height: 2),
                         buttons([UI.button("取消", close), UI.button(clash.replace.isEmpty ? "导入" : "替换", primary: true) { [weak self] in self?.install() }])]
            }
        }
        let v = UI.vstack(rows, spacing: 10)
        let box = BackgroundView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 24), v.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -24),
            v.topAnchor.constraint(equalTo: box.topAnchor, constant: 20), v.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -18),
            box.widthAnchor.constraint(equalToConstant: ImportWindow.width),
        ])
        let top = window.frame.maxY, left = window.frame.minX
        window.contentView = box
        box.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width: ImportWindow.width, height: box.fittingSize.height))
        window.setFrameTopLeftPoint(NSPoint(x: left, y: top))
    }

    func debugState() -> [String: Any] {
        ["stage": "\(stage)", "error": error, "name": pet?.name ?? "", "notice": clash.notice, "replace": clash.replace.map { $0.id },
         "texts": AddPetWindow.texts(in: window.contentView), "primary": AddPetWindow.primaries(in: window.contentView)]
    }
}

extension AppDelegate {
    @objc func showImport() {
        if importWindow == nil {
            let w = ImportWindow()
            w.onCheck = { [weak self] p in self?.importClash(p) ?? (p, .init()) }
            w.onInstall = { [weak self] p, old in self?.installImported(p, replacing: old) }
            importWindow = w
        }
        importWindow?.show()
    }

    /// 和已有的撞没撞。同一只 = 原编号一样、画面一样或名字一样的导入宠物：问替换。
    /// 和自己做的（或自带的）重名：那只绝不动，新来的改个名字
    private func importClash(_ p: CodexPet) -> (CodexPet, ImportWindow.Clash) {
        var p = p, c = ImportWindow.Clash()
        func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }
        let mine = ImportedPet.all(in: jobs.paths.pets), ids = Set(mine.map { $0.id })
        let asked = p.name
        if pets.contains(where: { !ids.contains($0.id) && same($0.displayName, asked) }) {
            p.name = Lacks.clean(asked, max: 18) + "（GPT）"
            c.renamed = p.name
        }
        c.replace = mine.filter { $0.id == p.petID || $0.sourceID == p.sourceID || $0.look == p.look || same($0.name, p.name) }
        if !c.replace.isEmpty {
            let n = c.replace.map { "“\($0.name)”" }.joined(separator: "、")
            c.notice = "已经导入过\(n)了。替换后，\(appDisplayName)里原来那份放进废纸篓，你电脑上的原文件不动。"
        } else if !c.renamed.isEmpty {
            c.notice = "你已经有一只“\(asked)”，不会动它；这只会用“\(p.name)”这个名字导入。"
        }
        return (p, c)
    }

    private func installImported(_ p: CodexPet, replacing old: [ImportedPet]) -> String? {
        // 换上来的站在旧的那只现在站的地方
        let spot = old.compactMap { o in controllers[o.id].map { [Double($0.pos.x), Double($0.pos.y)] } ?? defaults.array(forKey: "pos." + o.id) as? [Double] }.first
        do { try CodexInstall.install(p, replacing: old, pets: jobs.paths.pets) } catch { return (error as? ImportError)?.text ?? "没装进去。" }
        for o in old { forgetPet(o.id) }
        if let s = spot { defaults.set(s, forKey: "pos." + p.petID) }
        return adoptNewPet(p.petID) ? nil : "装进去了，但应用加载不了它。"
    }

    func debugImport(_ path: String, _ q: [String: String]) -> Data? {
        func json(_ o: Any) -> Data? { try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) }
        switch path {
        case "/debug/import/open": showImport()
        case "/debug/import/load": showImport(); importWindow?.load(URL(fileURLWithPath: q["path"] ?? ""))
        case "/debug/import/go": importWindow?.install()
        case "/debug/import/remove": return json(["error": removePet(q["id"] ?? "")?.text ?? ""])
        case "/debug/import/render": return importWindow.flatMap { WindowShot.png($0.window, dark: q["dark"] == "1") }
        case "/debug/import/state":
            var o = importWindow?.debugState() ?? [:]
            o["pets"] = pets.map { ["id": $0.id, "name": $0.displayName] }
            o["onDesktop"] = controllers.keys.sorted()
            o["removable"] = removeMenu()?.submenu?.items.map { $0.title } ?? []
            return json(o)
        default: return nil
        }
        return json(["ok": true])
    }
}
