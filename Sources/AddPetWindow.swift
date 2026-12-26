import AppKit

/// “添加宠物”窗口：填名字和照片 → 看看这台电脑能不能做 → 进度、提问、出错、做完。
/// 进度那几页的内容全从 JobCenter 读（它读任务文件夹），窗口关了任务照常进行，再打开接着看。
final class AddPetWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    enum Stage { case form, preflight, job }

    static let width: CGFloat = 600
    private let pad: CGFloat = 24
    private var inner: CGFloat { AddPetWindow.width - pad * 2 }

    let window: PlainWindow
    private let center: JobCenter
    private let debug = ProcessInfo.processInfo.environment["CATPETS_DEBUG"] == "1"
    private(set) var stage = Stage.form

    /// “先用示例宠物”
    var onSample: (() -> String?)?
    /// 完成页上的头像、已经加载好的那只宠物
    var petImage: ((String) -> NSImage?)?
    var pet: ((String) -> Pet?)?
    var hasAbout: ((Pet) -> Bool)?        // 菜单里有没有它的“关于<名字>…”
    var onClosed: (() -> Void)?

    // 表单
    private var draft = JobDraft()
    private var staging: URL?
    private var staged = 0
    private var badPhotos = 0
    /// 换照片重做：从没做成的那个任务回到填表。新任务真的开始了才扔掉原来那个，中途不做了它还在
    private struct Swap {
        let job: String             // 没做成的那个任务
        let why: String             // 它为什么没做成（制作工具写给主人的那句）
        let mustChange: Bool        // 原来那几张照片肯定不行，不换不让往下走
        var changed = false
    }
    private var swapping: Swap?
    private var nameField: NSTextField?
    private var notesField: NSTextField?
    private var hintLabel: NSTextField?
    private var nextButton: NSButton?
    private var photoBox: NSStackView?
    // 预检
    private var pre: Preflight?
    private var agentChoice: String? = nil
    private var formError = ""
    // 任务
    private var answerText = ""
    private var answerField: NSTextField?
    private var jobKey = ""
    private var showDetail = false
    private var detailFor = ""          // showDetail 是给哪一屏的；换了一屏就回到默认
    private var dropError = ""
    private var sampleNote = "", jobError = ""
    /// 像不像那一步：写了意见又点“像”，先提醒一次，再点才算
    private var confirmDropText = false
    private var showMore = false
    private var copied = false             // 预检页上的更新命令复制过了

    /// 给用户看的隐私说明：添加窗口、预检、README 用同一个说法
    static let privacyText = "蹲蹲自己不会上传照片。制作时，照片会经你自己的 Claude Code 或 Codex 发给它们的服务商，用来画图。转存时会去掉拍摄位置等信息。"

    /// “写实 / Q 版”的小示例图（应用包里的 style-examples/）
    static func styleExample(_ style: String) -> NSImage? {
        var c: [URL] = []
        if let e = ProcessInfo.processInfo.environment["CATPETS_STYLE_EXAMPLES"], !e.isEmpty { c.append(URL(fileURLWithPath: e)) }
        if let r = Bundle.main.resourceURL { c.append(r.appendingPathComponent("style-examples", isDirectory: true)) }
        for d in c {
            let f = d.appendingPathComponent(style + ".png")
            if FileManager.default.fileExists(atPath: f.path), let img = UI.image(f, maxSide: 288) { return img }
        }
        return nil
    }

    init(center: JobCenter) {
        self.center = center
        window = PlainWindow(contentRect: NSRect(x: 0, y: 0, width: AddPetWindow.width, height: 420),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
        super.init()
        window.title = "添加宠物"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        stage = center.job != nil ? .job : .form
        rebuild()
    }

    func show() {
        if debug { return }                 // 自测实例的窗口不上屏幕
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// 任务有变化
    func jobChanged() {
        if let s = swapping {
            if center.job?.id == s.job { return }       // 正在给它换照片：它还停在那儿，别把窗口切回去
            swapping = nil
        }
        if center.job != nil, stage != .job { stage = .job; jobKey = "" }
        if center.job == nil, stage == .job { stage = .form; resetForm(); rebuild() }
        if stage == .job { rebuild(onlyIfChanged: true) }
    }

    func windowWillClose(_ notification: Notification) {
        // 做完了、出错后关窗口 = 这个任务看过了；还在做的不受影响
        if stage == .job, center.job != nil, !center.active, center.snap.phase == .done, center.snap.imported { center.dismiss() }
        if stage != .job { leaveForm() }
        onClosed?()
    }

    /// 不填了：暂存的照片马上删掉，下次打开从头填；正在给没做成的任务换照片的，回到那个任务
    private func leaveForm() {
        swapping = nil
        resetForm()
        stage = center.job != nil ? .job : .form
        jobKey = ""
        rebuild()
    }

    /// 应用要退出了：没填完的表不留照片
    func quitting() { if stage != .job { clearStaging() } }

    // MARK: 换页

    private func rebuild(onlyIfChanged: Bool = false) {
        let view: NSView
        switch stage {
        case .form: view = buildForm()
        case .preflight: view = buildPreflight()
        case .job:
            if detailFor != jobView().rawValue { detailFor = jobView().rawValue; showDetail = jobView() == .done && Lacks.opensDetail(doneLacks()?.lacks ?? []) }
            let key = jobViewKey()
            if onlyIfChanged, key == jobKey { return }
            jobKey = key
            view = buildJob()
        }
        let box = BackgroundView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: pad),
            view.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -pad),
            view.topAnchor.constraint(equalTo: box.topAnchor, constant: 20),
            view.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -18),
            box.widthAnchor.constraint(equalToConstant: AddPetWindow.width),
        ])
        let top = window.frame.maxY
        window.contentView = box
        fitWindow(top: top)
        if stage == .form, let f = nameField, draft.name.isEmpty { window.makeFirstResponder(f) }
    }

    /// 窗口高度照内容来，左上角不动
    private func fitWindow(top: CGFloat) {
        guard let box = window.contentView else { return }
        let left = window.frame.minX
        box.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width: AddPetWindow.width, height: max(box.fittingSize.height, 160)))
        window.setFrameTopLeftPoint(NSPoint(x: left, y: top))
    }

    private func buttons(left: [NSView] = [], right: [NSView]) -> NSView {
        let row = UI.hstack(left + [UI.spring()] + right, spacing: 10)
        row.widthAnchor.constraint(equalToConstant: inner).isActive = true
        return row
    }

    private func title(_ s: String) -> NSTextField { UI.label(s, size: 17, weight: .semibold) }
    private func note(_ s: String, color: NSColor = .secondaryLabelColor) -> NSTextField { UI.label(s, size: 12, color: color, width: inner) }
    private func body(_ s: String, color: NSColor = .labelColor) -> NSTextField { UI.label(s, size: 13, color: color, width: inner) }

    // MARK: 第一页：名字和照片

    private func resetForm() {
        clearStaging()
        draft = JobDraft()
        badPhotos = 0
        formError = ""
        sampleNote = ""
        jobError = ""
        pre = nil
    }

    private func clearStaging() {
        if let s = staging { try? FileManager.default.removeItem(at: s) }
        staging = nil
        staged = 0
        draft.photos = []
    }

    private func buildForm() -> NSView {
        let name = NSTextField(string: draft.name)
        name.placeholderString = "比如：团团"
        name.delegate = self
        name.translatesAutoresizingMaskIntoConstraints = false
        name.widthAnchor.constraint(equalToConstant: 220).isActive = true
        nameField = name

        let species = NSSegmentedControl(labels: ["猫", "狗"], trackingMode: .selectOne, target: self, action: #selector(speciesChanged(_:)))
        species.selectedSegment = draft.species == "dog" ? 1 : 0
        func styleCard(_ id: String, _ text: String) -> ChoiceCard {
            let c = ChoiceCard(image: AddPetWindow.styleExample(id), text: text, selected: draft.style == id)
            c.onPick = { [weak self] in
                guard let self = self, self.draft.style != id else { return }
                self.draft.style = id
                self.rebuild()
            }
            return c
        }
        let style = UI.hstack([styleCard("realistic", "写实"), styleCard("chibi", "Q 版")], spacing: 10)

        let notes = NSTextField(string: draft.notes)
        notes.placeholderString = "有什么特别的地方？比如：左耳有块白（选填）"
        notes.delegate = self
        notes.translatesAutoresizingMaskIntoConstraints = false
        notes.widthAnchor.constraint(equalToConstant: inner - 72).isActive = true
        notesField = notes

        func row(_ t: String, _ v: NSView) -> NSView {
            let l = UI.label(t, color: .secondaryLabelColor)
            l.alignment = .right
            l.widthAnchor.constraint(equalToConstant: 60).isActive = true
            return UI.hstack([l, v], spacing: 12)
        }

        // 超过 4 张时照片排两行：缩小一点，窗口在 1280×800 的屏幕上还放得下
        let zone = DropZone(width: inner, height: draft.photos.isEmpty ? 104 : (draft.photos.count > 4 ? 44 : 64))
        zone.text = draft.photos.isEmpty ? "把它的照片拖到这里" : "还可以接着拖照片进来"
        zone.sub = draft.photos.isEmpty ? "至少一张全身照：从头到尾巴、到脚都拍到，正面侧面都行。3 到 6 张就够" : ""
        zone.onDrop = { [weak self] urls in self?.addPhotos(urls) }
        let choose = UI.button("选择照片…") { [weak self] in self?.choosePhotos() }

        let photos = UI.vstack([], spacing: 8)
        photoBox = photos
        fillPhotos()

        let hint = UI.label("", size: 12, color: .secondaryLabelColor, width: inner - 110)
        hintLabel = hint
        let next = UI.button("下一步", primary: true) { [weak self] in self?.goPreflight() }
        nextButton = next
        let cancel = swapping != nil ? UI.button("返回") { [weak self] in self?.leaveForm() }
                                 : UI.button("取消") { [weak self] in self?.window.performClose(nil) }

        let head: [NSView] = [
            title(swapping == nil ? "添加宠物" : "换几张照片，重新做一次"),
            note(swapping.map { ($0.why.isEmpty ? "" : "上次没做成：" + $0.why + "\n") + "重新开始以后，没做成的那份会移进废纸篓。" } ?? "放几张它的照片，会照着画成一只能待在桌面上的小宠物。"),
        ]
        let form: [NSView] = [
            UI.fixed(NSView(), height: 2),
            row("名字", name),
            row("它是", species),
            row("画成", style),
            row("备注", notes),
            UI.fixed(NSView(), height: 4),
            zone,
            UI.hstack([choose, hint], spacing: 12),
            photos,
            note(AddPetWindow.privacyText, color: UI.readable),
            UI.fixed(NSView(), height: 2),
            buttons(right: [cancel, next]),
        ]
        let v = UI.vstack(head + (swapping == nil ? asideRow() : []) + form, spacing: 10)
        refreshForm()
        return v
    }

    /// 放在一边的那几个（点过“另做一只”）：还在，能点回去。最近的在前，最多列三个
    private func asideRow() -> [NSView] {
        let list = center.asideJobs.prefix(3)
        guard let one = list.first else { return [] }
        func short(_ j: Job) -> String { j.petName.count > 12 ? String(j.petName.prefix(12)) + "…" : j.petName }
        func back(_ j: Job, _ t: String) -> NSView {
            UI.link(t) { [weak self] in self?.goBack(j.id) }
        }
        if list.count == 1 {
            let how = one.phase == .failed ? "没做成" : one.phase == .done ? "做完了，但没能放上桌面" : "还没做完"
            return [UI.hstack([UI.label("“\(short(one.job))”\(how)，东西都还留着。", size: 12, color: UI.readable), back(one.job, "回去看看")], spacing: 4)]
        }
        return [UI.hstack([UI.label("没做成的都还留着，点名字回去看：", size: 12, color: UI.readable)] + list.map { back($0.job, short($0.job)) }, spacing: 8)]
    }
    private func goBack(_ id: String) {
        resetForm()
        center.bringBack(id)
    }

    private func fillPhotos() {
        guard let box = photoBox else { return }
        box.arrangedSubviews.forEach { box.removeArrangedSubview($0); $0.removeFromSuperview() }
        if draft.photos.isEmpty { return }
        var cards: [NSView] = []
        let side: CGFloat = draft.photos.count > 4 ? 83 : 126
        for (i, p) in draft.photos.enumerated() {
            let card = NSView()
            let pic = PictureView(image: UI.image(p.file, maxSide: 300), width: side, height: side)
            let pop = NSPopUpButton(frame: .zero, pullsDown: false)
            pop.controlSize = .small
            pop.font = .systemFont(ofSize: 11)
            pop.addItem(withTitle: "拍的是哪一面？")
            PhotoView.allCases.forEach { pop.addItem(withTitle: $0.label) }
            pop.toolTip = "全身照要从头到尾巴、到脚都在画面里；没拍全的选“其他”"
            pop.selectItem(at: p.view.map { (PhotoView.allCases.firstIndex(of: $0) ?? 0) + 1 } ?? 0)
            pop.tag = i
            pop.target = self
            pop.action = #selector(viewChanged(_:))
            pop.translatesAutoresizingMaskIntoConstraints = false
            let del = PhotoPill(title: "移除", target: nil, action: #selector(ClosureButton.fire))
            del.target = del
            del.handler = { [weak self] in self?.removePhoto(i) }
            del.isBordered = false
            del.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(pic); card.addSubview(pop); card.addSubview(del)
            NSLayoutConstraint.activate([
                pic.topAnchor.constraint(equalTo: card.topAnchor), pic.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                pop.topAnchor.constraint(equalTo: pic.bottomAnchor, constant: 5), pop.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                pop.widthAnchor.constraint(equalToConstant: side),
                del.topAnchor.constraint(equalTo: pic.topAnchor, constant: 5), del.trailingAnchor.constraint(equalTo: pic.trailingAnchor, constant: -5),
            ])
            cards.append(card)
        }
        box.addArrangedSubview(FlowView(items: cards, cell: NSSize(width: side, height: side + 30), width: inner, gap: side < 100 ? 10 : 12))
    }

    /// 换照片：原来那几张肯定不行，还一张没动
    private var samePhotos: Bool { swapping.map { $0.mustChange && !$0.changed } ?? false }

    private func refreshForm() {
        var text = "", color = NSColor.secondaryLabelColor
        let b = draft.blockers
        if b.contains(.noPhotos) { text = "先放几张照片进来。" }
        else if b.contains(.untagged) { text = "给每张照片选一下拍的是哪一面。全身照要从头到尾巴、到脚都在画面里。" }
        else if b.contains(.noWholeBody) { text = JobDraft.wholeBodyText; color = UI.red }
        else if samePhotos { text = "还是原来那几张照片，先移除不合适的，或者加上合适的。" }
        else if b.contains(.noName) { text = "给它起个名字。" }
        else if draft.missingFront { text = "没有正面全身照，做出来可能不太像。想先试试也可以。"; color = UI.orange }
        else { text = "可以了。" }
        if badPhotos > 0 { text = "有 \(badPhotos) 张打不开，没有加进来。" + text }
        if !formError.isEmpty { text = formError; color = UI.red }
        let top = window.frame.maxY
        hintLabel?.stringValue = text
        hintLabel?.textColor = color
        if hintLabel?.window != nil { fitWindow(top: top) }        // 这一句可能从一行变两行
        nextButton?.isEnabled = b.isEmpty && !samePhotos
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let f = obj.object as? NSTextField else { return }
        if f === nameField { draft.name = String(f.stringValue.prefix(40)); refreshForm() }
        else if f === notesField { draft.notes = String(f.stringValue.prefix(200)) }
        else if f === answerField { answerText = f.stringValue; confirmDropText = false }
    }

    @objc private func speciesChanged(_ s: NSSegmentedControl) { draft.species = s.selectedSegment == 1 ? "dog" : "cat" }
    @objc private func viewChanged(_ p: NSPopUpButton) {
        guard p.tag < draft.photos.count else { return }
        let i = p.indexOfSelectedItem - 1
        draft.photos[p.tag].view = i >= 0 ? PhotoView.allCases[i] : nil
        formError = ""
        badPhotos = 0
        refreshForm()
    }

    private func removePhoto(_ i: Int) {
        guard i < draft.photos.count else { return }
        try? FileManager.default.removeItem(at: draft.photos[i].file)
        draft.photos.remove(at: i)
        swapping?.changed = true
        rebuild()
    }

    private func choosePhotos() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedFileTypes = ["jpg", "jpeg", "png", "heic", "heif"]
        panel.prompt = "选这些"
        panel.beginSheetModal(for: window) { [weak self] r in
            if r == .OK { self?.addPhotos(panel.urls) }
        }
    }

    static let maxPhotos = 8

    /// 填表时照片放在哪：任务文件夹旁边的一个临时文件夹，只有主人能进
    private func stagingDir() -> URL {
        if let d = staging { return d }
        let dir = center.paths.jobs.appendingPathComponent(".staging-\(getpid())-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        staging = dir
        return dir
    }

    /// 照片进来：马上转成去掉元数据、摆正方向的 jpg，放进暂存区；原文件不动
    func addPhotos(_ urls: [URL]) {
        let dir = stagingDir()
        badPhotos = 0
        formError = ""
        for u in urls {
            if draft.photos.count >= AddPetWindow.maxPhotos { formError = "最多放 \(AddPetWindow.maxPhotos) 张，多的没有加进来。"; break }
            staged += 1
            let dst = dir.appendingPathComponent("\(staged).jpg")
            do {
                try PhotoImport.convert(u, to: dst)
                draft.photos.append((dst, nil))
                swapping?.changed = true
            } catch {
                badPhotos += 1
            }
        }
        rebuild()
    }

    /// “换照片”：名字、猫狗、画风、备注、照片都填好，从没做成的任务回到第一页，照片可以增减
    private func swapPhotos() {
        guard let j = center.job else { return }
        let s = center.snap
        resetForm()
        draft = JobStore.draft(of: j)
        let old = draft.photos, dir = stagingDir()
        draft.photos = []
        for p in old {
            staged += 1
            let to = dir.appendingPathComponent("\(staged).jpg")
            if (try? FileManager.default.copyItem(at: p.file, to: to)) != nil { draft.photos.append((to, p.view)) }
        }
        swapping = Swap(job: j.id, why: Lacks.clean(s.errorMessage, max: 200), mustChange: s.errorCode == "photos_unusable")
        stage = .form
        rebuild()
    }

    /// 新任务已经建好：表清空；是换照片重做的，没做成的那个连照片一起进废纸篓
    private func handOver(_ j: Job) {
        clearStaging()
        draft = JobDraft()
        if swapping != nil { swapping = nil; center.deleteJob() }
        center.adopt(j, launching: true)
    }

    // MARK: 第二页：这台电脑能不能做

    private func goPreflight() {
        guard draft.blockers.isEmpty, !samePhotos else { return }
        stage = .preflight
        pre = nil
        copied = false
        rebuild()
        let paths = center.paths
        DispatchQueue.global().async {
            let p = Preflight.run(paths: paths)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.stage == .preflight else { return }
                self.pre = p
                self.rebuild()
            }
        }
    }

    private func check(_ ok: Bool?, _ text: String) -> NSView {
        let mark = UI.label(ok == nil ? "–" : (ok! ? "✓" : "✗"), size: 13, weight: .bold, color: ok == nil ? .tertiaryLabelColor : (ok! ? UI.green : UI.red))
        mark.alignment = .center
        mark.widthAnchor.constraint(equalToConstant: 18).isActive = true
        return UI.hstack([mark, UI.label(text, size: 13, color: ok == nil ? .secondaryLabelColor : .labelColor, width: inner - 30)], spacing: 6, align: .firstBaseline)
    }

    private func buildPreflight() -> NSView {
        let back = UI.button("上一步") { [weak self] in self?.stage = .form; self?.rebuild() }
        guard let p = pre else {
            let spin = NSProgressIndicator()
            spin.style = .spinning
            spin.controlSize = .small
            spin.startAnimation(nil)
            spin.translatesAutoresizingMaskIntoConstraints = false
            return UI.vstack([title("看看这台电脑能不能做"), UI.hstack([spin, UI.label("正在看…", color: .secondaryLabelColor)]),
                              UI.fixed(NSView(), height: 60), buttons(right: [back])], spacing: 12)
        }
        var rows: [NSView] = [title(verdict(p))]
        let envReady = FileManager.default.isExecutableFile(atPath: center.paths.skillEnv.appendingPathComponent("bin/python3").path)
        func ver(_ t: Preflight.Tool) -> String { t.version.isEmpty ? "" : " \(t.version)" }
        let fix = Preflight.updateCodex(p.codex.path ?? "")
        // 有 Codex 就用不着 Claude Code：它也太旧时只请人更新 Codex 这一个
        rows.append(p.claudeTooOld ? check(p.hasAgent || p.codexTooOld ? nil : false, "Claude Code\(ver(p.claude)) 太旧了，要 \(Preflight.oldestClaude) 或更新。在终端里运行 \(Preflight.updateClaude) 就能更新")
                                   : check(p.claude.found ? true : nil, p.claude.found ? "找到了 Claude Code\(ver(p.claude))" : "没找到 Claude Code"))
        rows.append(p.codexTooOld ? check(false, "Codex\(ver(p.codex)) 太旧了，还不会画图，要 \(Preflight.oldestCodex) 或更新。" + fix.how)
                                  : check(p.codex.found ? true : nil, p.codex.found ? "找到了 Codex\(ver(p.codex))（它自带画图）" : "没找到 Codex"))
        rows.append(check(p.python.found, p.python.found ? "找到了 python3\(ver(p.python))" : "没找到 python3。在终端里运行 xcode-select --install，装好就有"))
        rows.append(check(p.diskOK, p.diskOK ? "磁盘还剩 \(p.freeText)" : "磁盘只剩 \(p.freeText)，至少要留出 2 GB"))
        let kitOK = p.skill != nil && p.launcher != nil
        let kitRow = check(kitOK, kitOK ? (envReady ? "制作工具已经装好" : "制作工具在应用里；\(Preflight.firstUseText)")
                                 : (p.launcher == nil ? "应用里缺启动脚本，请重新安装应用" : (p.skillProblem.isEmpty ? "这一版应用里没有带上制作工具" : p.skillProblem)) + "，暂时做不了")
        if kitOK, let sk = p.skill, sk.hasPrefix("/") { kitRow.toolTip = "版本 \(SkillCheck.version(URL(fileURLWithPath: sk)))，\(SkillCheck.fileCount(URL(fileURLWithPath: sk))) 个文件\n\(sk)" }
        rows.append(kitRow)
        rows.append(UI.fixed(NSView(), height: 4))

        let sample = UI.button("先用示例宠物") { [weak self] in self?.useSample() }
        let recheck = UI.button("重新检查", primary: true) { [weak self] in self?.goPreflight() }
        var right: [NSView] = []
        if !sampleNote.isEmpty { rows.append(note(sampleNote, color: UI.doneText)) }
        if !formError.isEmpty { rows.append(note(formError, color: UI.red)) }

        if !p.toolsReady || !p.diskOK {
            rows.append(body("上面打叉的解决了，再点“重新检查”；也可以先放一只示例宠物上桌面。"))
            right = [back, sample, recheck]
        } else if !p.hasAgent {
            rows.append(body(p.codexTooOld ? (p.claudeTooOld ? "只更新 Codex 就够了，它一个就能从头做到尾。更新好了点“重新检查”。" : "更新好了点“重新检查”，就能从头到尾自动做。")
                             : p.claudeTooOld ? "更新好了点“重新检查”。Claude Code 自己不会画图：想全自动，就再装一个 Codex；不装的话，图要你用别的画图应用画好贴进来。"
                             : "没找到 Codex，也没找到 Claude Code，应用没法替你启动。Codex 一个就能从头做到尾；用 Claude Code 也行，不过它不会画图，图要你自己画好贴进来。装好点“重新检查”。"))
            rows.append(note("用的是别的 agent？应用先把工具准备好，再给你一句话，贴给它就能做。", color: UI.readable))
            let own = UI.button("我自己开 agent 来做") { [weak self] in self?.prepareOnly() }
            rows.append(UI.fixed(NSView(), height: 2))
            // 更新一下只要一两分钟，主按钮是“重新检查”；什么都没装的要折腾一阵，先给他一只示例看看
            if p.codexTooOld || p.claudeTooOld { rows.append(buttons(left: [back] + copyLink(p.codexTooOld ? fix.command : Preflight.updateClaude), right: [own, sample, recheck])) }
            else { rows.append(buttons(left: [back, UI.link("重新检查") { [weak self] in self?.goPreflight() }], right: [own, UI.button("先用示例宠物", primary: true) { [weak self] in self?.useSample() }])) }
            return UI.vstack(rows, spacing: 9)
        } else if !p.hasImageTool {
            let byHand = "应用给出提示词和参考图，你用平时用的画图应用画好，再把图拖回来；\(draft.imagesText)，得自己一张张来。"
            let photos = "手动贴图时，照片由你自己交给画图应用；" + AddPetWindow.privacyText
            if p.codexTooOld {      // 先更新，这一页就只说更新；手动贴图是退路，终端里要确认什么，开始以后那一页会说
                rows.append(body("Claude Code 自己不会画图，要借 Codex 来画。更新好了点“重新检查”，就能从头到尾自动做。"))
                rows.append(note("不想更新，就手动贴图：" + byHand, color: UI.readable))
                rows.append(note(photos, color: UI.readable))
                rows.append(UI.fixed(NSView(), height: 2))
                rows.append(buttons(left: [back] + copyLink(fix.command), right: [sample, UI.button("手动贴图") { [weak self] in self?.start(source: "manual") }, recheck]))
                return UI.vstack(rows, spacing: 9)
            }
            rows.append(body("这台电脑上没找到能画图的工具（Claude Code 自己不会画图）。"))
            rows.append(body("推荐手动贴图：不用再装别的。" + byHand))
            rows.append(note("不想动手，就先放一只示例宠物；或者装好 Codex 后再点“重新检查”。", color: UI.readable))
            rows.append(note(photos, color: UI.readable))
            rows.append(ask(p.agent(prefer: agentChoice)?.kind ?? "", envReady ? "终端打开后，" : "工具装好后，"))
            let manual = UI.button("手动贴图", primary: true) { [weak self] in self?.start(source: "manual") }
            let again = UI.link("重新检查") { [weak self] in self?.goPreflight() }
            rows.append(UI.fixed(NSView(), height: 2))
            rows.append(buttons(left: [back, again], right: [sample, manual]))
            return UI.vstack(rows, spacing: 9)
        } else {
            let who = p.agent(prefer: agentChoice)
            if p.claude.found, !p.claudeTooOld, p.testAgent == nil {      // 走到这里 Codex 一定能用：画图靠它
                let pop = NSPopUpButton(frame: .zero, pullsDown: false)
                pop.addItems(withTitles: ["Codex", "Claude Code"])
                pop.selectItem(at: who?.kind == "codex" ? 0 : 1)
                pop.target = self
                pop.action = #selector(agentChanged(_:))
                let why = who?.kind == "codex" ? "Codex 自带画图，推荐用它。" : "Claude Code 自己不会画图，会借这台电脑上的 Codex 来画。"
                rows.append(fact("让谁来做", UI.hstack([pop, UI.label(why, size: 12, color: UI.readable)], spacing: 10), align: .centerY))
            }
            let name = who?.kind == "codex" ? "Codex" : (who?.kind == "claude" ? "Claude Code" : "测试用的 agent")
            let first = envReady ? "终端打开后，" : "工具装好后，"
            // 开始之前把代价说清楚：大概多久、用谁的额度、最多画几张、照片给谁
            let quota = who?.kind == "claude" ? "你自己的 Claude Code 额度，画图算在你的 Codex 额度上。" : "你自己的 \(name) 额度。"
            var how = "打开一个终端窗口，由你自己的 \(name) 来做。"
            if !envReady { how += "先装几分钟工具，等着就行。" }
            if who?.kind != "claude" { how += AddPetWindow.asksFirst(who?.kind ?? "", first) }
            for (t, answer) in [("怎么做", how + "画好定妆照后会先问你像不像。"), ("要多久", Preflight.timeText + Preflight.awakeText),
                                ("用谁的额度", quota + "要画的图\(draft.imagesText)。"), ("照片发给谁", AddPetWindow.privacyText)] {
                rows.append(fact(t, UI.label(answer, size: 13, width: inner - factHead - 12)))
            }
            if draft.missingFront { rows.append(note("提醒：没有正面全身照，做出来可能不太像。", color: UI.orange)) }
            if who?.kind == "claude" { rows.append(ask("claude", first)) }
            let go = UI.button("开始做", primary: true) { [weak self] in self?.start(source: "auto") }
            right = [back, sample, go]
        }
        rows.append(UI.fixed(NSView(), height: 2))
        rows.append(buttons(right: right))
        return UI.vstack(rows, spacing: 9)
    }

    /// 查完以后标题直接写结论：能不能做，不能的话先做哪一件
    private func verdict(_ p: Preflight) -> String {
        if !p.toolsReady || !p.diskOK { return "这台电脑现在还做不了" }
        if p.hasAgent { return p.hasImageTool ? "这台电脑可以做" : p.codexTooOld ? "更新 Codex，就能自动画图" : "可以做，图要你自己画" }
        return p.codexTooOld ? "先更新 Codex" : p.claudeTooOld ? "先更新 Claude Code" : "先装一个 Codex"
    }
    /// 更新要敲的那条命令，点一下就能去终端里粘贴
    private func copyLink(_ command: String) -> [NSView] {
        command.isEmpty ? [] : [UI.link(copied ? "复制好了，去终端粘贴" : "复制更新命令") { [weak self] in
            guard let self = self else { return }
            if !self.debug {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            self.copied = true
            self.rebuild()
        }]
    }

    /// 终端里一开始会先问的话，开始之前就说清楚。Claude Code 在每个新文件夹都先问要不要信任它，光按回车是退出；信不信任由用户自己定，应用不替他选
    static var trustHow: String { "这个文件夹是\(appDisplayName)刚为这次制作建的，里面是你的照片和制作要求。\n同意就用方向键选 “Yes, I trust this folder” 再按回车；直接按回车会退出，就做不成。" }
    static func asksFirst(_ kind: String, _ lead: String) -> String {
        switch kind {
        case "claude": return lead + "Claude Code 会先问要不要信任这个文件夹（Trust this folder?）。" + trustHow
        case "codex": return lead + "Codex 可能会先问你一两句，回答了才会开始做。"
        default: return lead + "它可能会先问你一两句，回答了才会开始做。"
        }
    }
    /// Claude Code 那一句漏看了就做不成：放进浅黄底的一块，挨着按钮
    private func ask(_ kind: String, _ lead: String, title: String = "开始以后，要在终端里确认一次") -> NSView {
        kind == "claude" ? callout(title, AddPetWindow.asksFirst(kind, lead)) : body(AddPetWindow.asksFirst(kind, lead))
    }
    private func callout(_ title: String, _ text: String) -> NSView {
        let w = inner - 2 * Callout.pad
        return Callout([UI.label(title, size: 13, weight: .semibold, width: w), UI.label(text, size: 13, width: w)], width: inner)
    }

    /// 左边是问的事，右边是答案，一眼能找到要看的那条
    private let factHead: CGFloat = 72
    private func fact(_ t: String, _ answer: NSView, align: NSLayoutConstraint.Attribute = .firstBaseline) -> NSView {
        let l = UI.label(t, size: 13, weight: .medium, color: UI.readable)
        l.widthAnchor.constraint(equalToConstant: factHead).isActive = true
        return UI.hstack([l, answer], spacing: 12, align: align)
    }

    /// 任务是用“终端”打开的：把它叫到前面来。只切过去，不替用户按任何键
    private func toTerminal() {
        if debug { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first?.activate(options: [.activateAllWindows])
    }

    @objc private func agentChanged(_ p: NSPopUpButton) {
        agentChoice = p.indexOfSelectedItem == 0 ? "codex" : "claude"
        rebuild()
    }

    private func useSample() {
        if let err = onSample?() { sampleNote = ""; formError = err } else { formError = ""; sampleNote = "示例宠物已经放到桌面上了。它只有待机和打招呼两个动作。" }
        rebuild()
    }

    /// 建任务文件夹（照片、request.json、自查）。失败时把原因写在页面上
    private func createJob(source: String) -> Job? {
        do {
            let dir = try JobStore.create(draft, source: source, paths: center.paths)
            guard let j = Job(dir: dir) else { throw JobError.message("任务文件夹读不回来") }
            return j
        } catch {
            formError = "\(error)"
            rebuild()
            return nil
        }
    }

    private func start(source: String) {
        guard let p = pre, let a = p.agent(prefer: agentChoice), let j = createJob(source: source) else { return }
        handOver(j)
        launch(kind: a.kind, bin: a.bin, codex: a.codex)
    }

    /// 只把工具准备好；好了以后任务页上给出要贴的那句话（ownAgent 那一页）
    private func prepareOnly() {
        guard let j = createJob(source: "auto") else { return }
        handOver(j)
        launch(kind: "prepare", bin: "")
    }

    private func launch(kind: String, bin: String, codex: String = "") {
        _ = center.launch(kind: kind, bin: bin, codex: codex)
        stage = .job
        jobKey = ""
        rebuild()
    }

    // MARK: 第三页：进度、提问、出错、做完

    private enum JobView: String { case done, badPack, failed, tooNew, setupFailed, interrupted, stopped, question, ownAgent, progress }

    private func jobView() -> JobView {
        let s = center.snap
        if s.phase == .formatTooNew { return .tooNew }
        if s.phase == .done { return (s.imported || center.importedPet != nil) ? .done : (center.importProblems.isEmpty ? .progress : .badPack) }
        if center.opening, s.phase != .cancelled { return .progress }       // 终端正在打开：run/ 里还是上一次的样子，不留在旧的那一页
        if s.phase == .failed { return .failed }
        if s.liveness == .setupFailed, s.phase == .starting || s.phase == .running || s.phase == .needsAnswer { return .setupFailed }
        // 正在等你回答时终端被关了：照样先把问题给你看，答完会自己重新打开终端
        if s.interrupted && s.phase != .needsAnswer || center.neverStarted { return .interrupted }
        if s.phase == .needsAnswer, let q = s.question, center.hint == .none, !(center.job?.hasAnswer(q.id) ?? false) { return .question }
        if s.phase == .starting, !s.say.isEmpty { return .ownAgent }
        if let h = center.halted, h.sure { return .stopped }
        return .progress
    }

    private func jobViewKey() -> String {
        let s = center.snap
        return "\(jobView().rawValue)|\(s.seq)|\(s.message)|\(s.liveness)|\(center.hint)|\(s.question?.needs.filter { $0.present }.count ?? 0)|\(showDetail)|\(dropError)|\(center.launchError)|\(s.looksStalled)|\(s.toolsReady != nil)|\(s.quietAtStart)|\(center.importProblems.count)|\(sampleNote)|\(jobError)|\(confirmDropText)|\(showMore)|\(center.answerReceived)|\(center.opening)|\(center.stillOpen)|\(s.say.isEmpty)|\(center.halted?.face ?? "")|\(s.heldFace)|\(center.sameMinutes ?? 0)|\(s.noWalk)"
    }

    private func buildJob() -> NSView {
        guard let j = center.job else { return UI.vstack([title("没有在做的任务")]) }
        answerField = nil
        switch jobView() {
        case .done: return buildDone(j)
        case .badPack: return buildBadPack(j)
        case .failed: return buildFailed(j)
        case .tooNew:
            return UI.vstack([title("这个任务打不开"), body("它是更新版本的应用建的，请先更新应用。"),
                              buttons(left: [anotherLink()], right: [UI.button("关闭", primary: true) { [weak self] in self?.window.performClose(nil) }])], spacing: 12)
        case .setupFailed: return buildSetupFailed(j)
        case .interrupted: return buildInterrupted(j)
        case .stopped: return buildStopped(j, center.halted!)
        case .question: return buildQuestion(j, center.snap.question!)
        case .ownAgent: return buildOwnAgent(j, center.snap.say)
        case .progress: return buildProgress(j)
        }
    }

    private func header(_ j: Job, _ text: String, sub: String) -> NSView {
        // 整张放进去，不裁成方的：头常常在照片最上面，居中一裁耳朵就没了。框跟着照片的比例走
        let img = j.photoFiles.first.flatMap { UI.image($0, maxSide: 200) }
        var box = NSSize(width: 60, height: 60)
        if let s = img?.size, s.width > 0, s.height > 0 {
            let k = min(80 / s.width, 60 / s.height)
            box = NSSize(width: max(20, (s.width * k).rounded()), height: max(20, (s.height * k).rounded()))
        }
        let pic = PictureView(image: img, width: box.width, height: box.height, fill: false)
        let t = UI.label(text, size: 17, weight: .semibold)
        let s = UI.label(sub, size: 12, color: .secondaryLabelColor, width: inner - box.width - 18)
        return UI.hstack([pic, UI.vstack([t, s], spacing: 3)], spacing: 14)
    }

    private func cancelButton() -> NSButton {
        UI.button("取消制作") { [weak self] in self?.confirmCancel() }
    }
    private func closeButton(_ t: String = "关闭窗口") -> NSButton {
        UI.button(t) { [weak self] in self?.window.performClose(nil) }
    }

    /// 没做成的先放在一边，去做别的。什么都不删，第一页上能点回来
    private func anotherLink() -> NSButton {
        UI.link("另做一只") { [weak self] in self?.center.setAside() }
    }
    private func deleteLink() -> NSButton {
        UI.link("删除这个任务") { [weak self] in self?.confirmCancel() }
    }

    private func confirmCancel() {
        guard let j = center.job else { return }
        if debug { center.cancel(); return }
        let a = NSAlert()
        a.messageText = "不做“\(j.petName)”了？"
        a.informativeText = "已经画好的部分和放进来的照片会一起移进废纸篓。"
        a.addButton(withTitle: "不做了")
        a.addButton(withTitle: "接着做")
        a.beginSheetModal(for: window) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.center.cancel() }
        }
    }

    /// 手动贴图的图不计数（一直是 0），刚开始也是 0：这时不写，免得和已经画好的图对不上
    private func imagesLine(_ s: JobSnapshot) -> String? {
        s.imagesMax > 0 && s.imagesUsed > 0 ? "已经画了 \(s.imagesUsed) 张图。最多画 \(s.imagesMax) 张，不一定画满" : nil
    }

    private func buildProgress(_ j: Job) -> NSView {
        let s = center.snap, cut = s.interrupted && !center.opening, silent = center.halted?.why == .silent
        // 要用户去一趟终端的几种，标题就写这件事；正在做哪只、第几步放到下面一行
        let go = silent ? "很久没动静了，去终端看一眼" : s.quietAtStart ? "去终端看一眼，它在等你回答" : center.hint == .sayContinue ? "它停下来了，去终端说声“继续”" : ""
        var rows: [NSView] = [go.isEmpty ? header(j, "正在做：\(j.petName)", sub: center.stepLine) : header(j, go, sub: whereAt(j, s, "第"))]
        let bar = NSProgressIndicator()
        bar.style = .bar
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.widthAnchor.constraint(equalToConstant: inner).isActive = true
        if s.phase == .starting || s.stepTotal <= 0 {
            bar.isIndeterminate = true
            if !debug { bar.startAnimation(nil) }
        } else {
            bar.isIndeterminate = false
            bar.minValue = 0
            bar.maxValue = Double(s.stepTotal)
            var v = Double(max(s.stepIndex - 1, 0))
            if let d = s.subDone, let t = s.subTotal, t > 0 { v += min(Double(d) / Double(t), 1) }
            if s.phase == .done { v = Double(s.stepTotal) }
            bar.doubleValue = v
        }
        rows.append(bar)
        // 和标题下面写的是同一句（它没写别的话时，用的就是这一步的名字），不重复
        var message = s.message == s.stepTitle ? "" : s.message
        if center.opening, s.phase != .starting { message = "正在打开终端窗口，从上次停下的地方接着做…" }
        else if s.phase == .running, s.message.isEmpty { message = "正在接着做…" }
        if s.phase == .starting {
            message = s.liveness != .alive && center.agentKind != "prepare" ? "正在打开终端窗口…" : s.toolsReady == nil ? "正在准备工具。\(Preflight.firstUseText)，这段时间等着就行；装过一次以后就快了。" : ""
        }
        if s.phase == .done { message = "做完了，正在检查成品…" }
        if silent, !message.isEmpty { message = "最后一次说的是：" + message }
        if s.quietAtStart {
            rows.append(s.phase == .starting && center.agentKind == "claude"
                ? callout("多半是在问要不要信任这个文件夹（Trust this folder?）", AddPetWindow.trustHow + "\n没登录的要先登录。")
                : callout("多半是有一句话要你回答，比如要先登录", "它打开以后一直没有动静。回答了就会接着做。"))
        } else if s.phase == .starting, s.toolsReady != nil { rows.append(ask(center.agentKind, "工具好了，看一下终端：", title: "现在去终端里确认一次")) }
        else if !message.isEmpty { rows.append(body(message)) }
        if s.phase == .starting, s.liveness == .alive, s.toolsReady == nil { rows.append(note(AddPetWindow.asksFirst(center.agentKind, "装好以后，"), color: UI.readable)) }
        if let d = s.subDone, let t = s.subTotal, t > 0, s.phase == .running { rows.append(note("这一步做到第 \(min(d + 1, t)) 个，共 \(t) 个")) }
        if let m = center.sameMinutes {
            let long = m < 60 ? "\(m) 分钟" : "\(m / 60) 小时" + (m % 60 > 0 ? " \(m % 60) 分钟" : "")
            rows.append(note("这一项已经做了 \(long)，" + (j.writing ? "还在出新文件，没有停。" : "有的要算很久。"), color: UI.readable))
        }
        if s.noWalk { rows.append(body("这只不会走路：走路试完了，没通过检查，先不放进来。它会待在原地，可以拖着它换地方。别的动作接着做。")) }
        if s.stepPhase == "build", s.phase == .running { rows.append(note("这一步在你的电脑上算，通常要半小时左右。")) }
        if s.finalCheck { rows.append(note("最后检查时会另开一个 AI 来复查，可能要十几分钟。查出毛病会退回前面去修，步骤数往回跳是正常的。")) }
        if let t = imagesLine(s) { rows.append(note(t)) }

        // 标题下（stepLine）已经说了等它收到、收到了的，这里不再说一遍；中断时标题下写的是“中断了”，才在这里说
        let told = s.phase == .needsAnswer && !cut
        switch center.hint {
        case .waiting where told: break
        case .waiting: rows.append(note("你的回答写好了，等它收到…", color: .secondaryLabelColor))
        case .none where center.answerReceived && s.phase == .needsAnswer && !told: rows.append(note("它收到你的回答了，接着做。", color: .secondaryLabelColor))
        case .sayContinue where s.quietAtStart: break       // 它还没开始听，不是停下了；上面已经请用户去终端看了
        case .sayContinue: rows.append(note("它等得太久，已经停下了。回到那个终端窗口，跟它说一句“继续”就行。", color: UI.orange))
        case .relaunched: rows.append(note("刚才没人在听，已经重新打开终端接着做。", color: .secondaryLabelColor))
        case .none: break
        }
        if silent { rows.append(note("已经 \(max(1, Int(JobSnapshot.silentLimit / 60))) 分钟没有一点动静，可能停了，比如额度用完。停了就跟它说一句“继续”，还在动就不用管。", color: UI.orange)) }
        if s.looksStalled { rows.append(note("已经 15 分钟没有新进展了。有的步骤本来就要算很久，也可能是停了：去你运行它的那个窗口看一眼。", color: UI.orange)) }
        if !center.launchError.isEmpty { rows.append(note(center.launchError, color: UI.red)) }
        // 它已经停下、要用户去终端说“继续”时，不说“正在进行”
        if s.liveness == .alive, center.hint != .sayContinue, !s.quietAtStart, !silent { rows.append(note("终端窗口里正在进行，别关它；笔记本也别合上盖子。这个窗口可以关，做好了会自己上桌面。", color: UI.readable)) }
        rows.append(UI.fixed(NSView(), height: 2))
        var right: [NSView] = [closeButton()]
        if cut { right.append(UI.button("继续", primary: true) { [weak self] in self?.center.resume() }) }
        else if s.quietAtStart || silent || center.hint == .sayContinue || s.phase == .starting && s.toolsReady != nil { right.append(UI.button("去终端", primary: true) { [weak self] in self?.toTerminal() }) }
        rows.append(buttons(left: [cancelButton()], right: right))
        return UI.vstack(rows, spacing: 10)
    }

    /// 用户自己开 agent 来做：工具准备好了，等他把这句话贴过去。关掉窗口再打开，还是这一页
    private func buildOwnAgent(_ j: Job, _ say: String) -> NSView {
        let f = NSTextField(wrappingLabelWithString: say)
        f.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        f.isSelectable = true
        f.preferredMaxLayoutWidth = inner
        f.translatesAutoresizingMaskIntoConstraints = false
        let copy = UI.button("复制这句话", primary: true) { [weak self] in
            guard let self = self, !self.debug else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(say, forType: .string)
        }
        let open = UI.button("打开任务文件夹") { [weak self] in
            guard let self = self, !self.debug else { return }
            NSWorkspace.shared.open(j.dir)
        }
        return UI.vstack([header(j, "等你的 agent 来做：\(j.petName)", sub: "它一开始做，这里就会显示进度"),
                          body("工具准备好了。在任务文件夹里打开你自己的 agent，把下面这句话贴给它："), f, UI.fixed(NSView(), height: 2),
                          buttons(left: [cancelButton()], right: [open, copy])], spacing: 10)
    }

    private func stoppedAt(_ s: JobSnapshot, _ lead: String = "停在第") -> String {
        s.stepTotal > 0 ? "\(lead) \(s.stepIndex) 步，共 \(s.stepTotal) 步" + (s.stepTitle.isEmpty ? "" : " · \(s.stepTitle)") : "还没开始"
    }
    /// 标题写了别的话时，下面这一行交代是哪只、第几步
    private func whereAt(_ j: Job, _ s: JobSnapshot, _ lead: String) -> String { (s.stepTotal > 0 ? "正在做：" : "") + j.petName + " · " + stoppedAt(s, lead) }

    /// 终端还开着，它自己停在半路了：说清楚为什么、要不要用户去说一句
    private func buildStopped(_ j: Job, _ h: JobStop) -> NSView {
        let s = center.snap
        let resume = "它会从停下的地方接着做，已经画好的不会重画。"
        // 标题只说要不要用户动手、做什么：两秒钟就该看明白
        let head: String, text: String
        var more = ""
        switch h.why {
        case .limit:
            let time = h.resets.map { JobStop.when($0) }
            switch h.wait ?? .alone {
            case .alone:
                head = "额度用完了，先不用管"
                text = (time.map { "\($0) 恢复，到时候 " } ?? "到了恢复的时间，") + "Claude Code 一般会自己接着做。"
                more = "终端窗口别关，笔记本也别合上盖子。" + (time == nil ? "过了恢复的时间还没动静，就去终端跟它说一句“继续”，已经画好的不会重画。" : "到时候它要是没接着做，这里会告诉你。")
            case .long:
                head = "额度用完了，" + (time.map { "\($0) 恢复" } ?? "要等很久")
                text = "要等一天以上，它不会自己接着做。现在可以把终端窗口关掉，恢复以后在这里点“继续”，" + resume
            case .over:
                head = "额度恢复了，去终端说声“继续”"
                text = "它没有自己接着做。去终端跟它说一句“继续”，" + resume
                if h.far { more = "那里还摆着几个选项的话，先按一下 Esc。" }
            }
        case .busy: head = "被限住了，过几分钟去说声“继续”"; text = "它一下子用得太多，被限住了。过几分钟去终端跟它说一句“继续”，" + resume
        case .login: head = "登录失效了，要你重新登录"; text = "去终端窗口输入 /login 重新登录，再跟它说一句“继续”，" + resume
        case .billing: head = "账号或账单有问题，要你去看看"; text = "去终端看看它写了什么，弄好以后跟它说一句“继续”，" + resume
        case .service: head = "连不上服务，过一会儿去说声“继续”"; text = "它试了几次都不行。过一会儿去终端跟它说一句“继续”，" + resume
        case .error: head = "它出错停下来了，等你去看看"; text = "去终端看看它写了什么，再跟它说一句“继续”，" + resume
        case .pressed: head = "它在终端里被按停了"; text = "想接着做，就去终端跟它说一句“继续”，" + resume
        case .said, .silent: head = "它停下来了，去终端说声“继续”"; text = "它说完话就停下了，还没做完。去终端看看它最后说了什么，没有别的事就跟它说一句“继续”，" + resume
        }
        var rows: [NSView] = [header(j, head, sub: whereAt(j, s, "停在第")), body(text)]
        if !more.isEmpty { rows.append(note(more, color: UI.readable)) }
        // 出错时它自己写的那一行（额度什么时候恢复、哪里出的错），原话照登，密钥遮掉
        let words = Words.show(Lacks.clean(h.words, max: 400), max: 160)
        if !words.isEmpty { rows.append(note("它写的是：" + words)) }
        if let t = imagesLine(s) { rows.append(note(t)) }
        rows.append(UI.fixed(NSView(), height: 2))
        rows.append(buttons(left: [cancelButton()], right: [closeButton(), UI.button("去终端", primary: h.needsYou) { [weak self] in self?.toTerminal() }]))
        return UI.vstack(rows, spacing: 10)
    }

    private func buildInterrupted(_ j: Job) -> NSView {
        let s = center.snap
        if s.phase == .starting {       // 连 status.json 都没有：什么都还没做，不说“中途”“接着做”
            let never = center.neverStarted, closed = s.liveness == .windowClosed, claude = center.agentKind == "claude"
            let look = "看看终端里它最后说了什么，比如要先登录，弄好以后点“重新开始”。"
            var rows: [NSView] = [header(j, never || closed ? "还没开始：\(j.petName)" : "还没开始就退出了：\(j.petName)", sub: "照片和要求都还在")]
            if never { rows.append(center.launchError.isEmpty ? body("终端窗口没有打开，还没开始做。点“再试一次”会重新打开。") : note(center.launchError, color: UI.red)) }
            else if closed { rows += [body("终端窗口被关掉了，还没开始做。点“重新开始”会再打开一次。"), note(AddPetWindow.asksFirst(center.agentKind, "打开后，"), color: UI.readable)] }
            else if claude { rows += [body("多半是没有选信任这个文件夹（Trust this folder?）。" + AddPetWindow.trustHow + "\n点“重新开始”会再问一次。"), note("不是这个原因的话，" + look, color: UI.readable)] }
            else { rows.append(body(look)) }
            if !center.launchError.isEmpty, !never { rows.append(note(center.launchError, color: UI.red)) }
            rows.append(UI.fixed(NSView(), height: 2))
            rows.append(buttons(left: [cancelButton()], right: [closeButton(), UI.button(never ? "再试一次" : "重新开始", primary: true) { [weak self] in self?.center.resume() }]))
            return UI.vstack(rows, spacing: 10)
        }
        let why = s.liveness == .windowClosed ? "终端窗口被关掉了。" : "它中途退出了。"
        let until = s.heldUntil.map { JobStop.when($0) }        // 额度用完以后窗口才关的：恢复以前点“继续”也没用
        var rows: [NSView] = [s.held == nil ? header(j, "中断了：\(j.petName)", sub: stoppedAt(s))
                                            : header(j, until.map { "额度用完了，\($0) 恢复" } ?? "额度恢复了，可以接着做", sub: whereAt(j, s, "停在第")),
                              body(until == nil ? why + "已经画好的都留着，点“继续”会从停下的地方接着做，不会重画。"
                                                : "先不用管它。恢复以后点“继续”，会从停下的地方接着做，已经画好的不会重画。")]
        if let t = imagesLine(s) { rows.append(note(t)) }
        if !center.launchError.isEmpty { rows.append(note(center.launchError, color: UI.red)) }
        rows.append(UI.fixed(NSView(), height: 2))
        rows.append(buttons(left: [cancelButton()], right: [closeButton(), UI.button("继续", primary: until == nil) { [weak self] in self?.center.resume() }]))
        return UI.vstack(rows, spacing: 10)
    }

    private func buildSetupFailed(_ j: Job) -> NSView {
        let s = center.snap
        var rows: [NSView] = [header(j, "工具没装好", sub: j.petName), body("制作工具没有准备成功，所以还没开始画。常见原因是没联网，或者缺 python3。解决后点“再试一次”。")]
        if !s.setupLogTail.isEmpty {
            let f = NSTextField(wrappingLabelWithString: s.setupLogTail)
            f.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
            f.textColor = .secondaryLabelColor
            f.isSelectable = true
            f.preferredMaxLayoutWidth = inner
            f.maximumNumberOfLines = 12
            f.translatesAutoresizingMaskIntoConstraints = false
            rows.append(f)
        }
        if !center.launchError.isEmpty { rows.append(note(center.launchError, color: UI.red)) }
        rows.append(UI.fixed(NSView(), height: 2))
        rows.append(buttons(left: [cancelButton()], right: [closeButton(), UI.button("再试一次", primary: true) { [weak self] in self?.center.resume() }]))
        return UI.vstack(rows, spacing: 10)
    }

    /// 问题的原话要完整给主人看，不截断。标题要让人一眼看出在问什么：第一句本身是在问、或者总共就一句，又放得进一行，就拿它当标题，其余写在下面；
    /// 不然用一句短的当标题，原话整段写在下面。
    /// 是制作工具写的外来文字：控制字符、方向控制符一行一行洗掉，换行留着
    static func split(_ q: JobQuestion, name: String, width: CGFloat) -> (title: String, rest: String) {
        let short = q.kind == "likeness" ? "这样画像不像\(name)？" : q.needs.isEmpty ? "有件事要问你" : "请你帮着画几张图"
        var lines: [String] = []
        for l in q.text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines) {
            let t = Lacks.clean(l, max: 20000)
            if !t.isEmpty || !(lines.last ?? "").isEmpty { lines.append(t) }        // 空行最多留一个
        }
        while lines.last == "" { lines.removeLast() }
        guard let top = lines.first else { return (q.kind == "likeness" ? short : "要你看一眼", "") }
        var end = top.endIndex, asks = false
        if let i = top.firstIndex(where: { "？?。！!".contains($0) }) {
            asks = "？?".contains(top[i])
            end = top.index(after: i)
            while end < top.endIndex, "”’」』)）】？?！!".contains(top[end]) { end = top.index(after: end) }
        }
        let first = String(top[..<end])
        let rest = ([top[end...].trimmingCharacters(in: .whitespaces)] + lines.dropFirst()).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let fits = (first as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 17, weight: .semibold)]).width <= width
        // 手动贴图那一页下面就是一张张的格子，第一句说的是要画什么，也能当标题
        if fits, asks || !q.needs.isEmpty || rest.isEmpty && q.kind != "likeness" { return (first, rest) }
        return (short, lines.joined(separator: "\n"))
    }

    /// 看大图：一律交给“预览”，不按文件自己的类型打开。图是制作工具给的，不能让一个换了后缀的文件借这一点跑起来
    private var enlarged: [String] = []
    private func enlarge(_ f: URL) {
        if debug { enlarged.append(f.path); return }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") else { NSWorkspace.shared.activateFileViewerSelecting([f]); return }
        NSWorkspace.shared.open([f], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    private typealias Pic = (file: URL, image: NSImage?)
    private func buildQuestion(_ j: Job, _ q: JobQuestion) -> NSView {
        let made: [Pic] = q.images.prefix(6).map { ($0, UI.image($0, maxSide: 900)) }
        let photos: [Pic] = q.compare.prefix(6).map { ($0, UI.image($0, maxSide: 900)) }
        return Room.fit(709) { questionPage(j, q, made, photos, $0) }
    }

    // 提问：按 options 通用地画，不认识的 kind 也能显示。made 是画出来的，photos 是拿来对照的照片
    private func questionPage(_ j: Job, _ q: JobQuestion, _ made: [Pic], _ photos: [Pic], _ room: Room) -> NSView {
        let words = AddPetWindow.split(q, name: j.petName, width: inner - 66)
        var rows: [NSView] = [header(j, words.title, sub: "正在做：\(j.petName) · \(center.snap.stepTotal > 0 ? "第 \(center.snap.stepIndex) 步，共 \(center.snap.stepTotal) 步" : "等你回答")")]
        // 特别长的话放进能滚动的一块，窗口不会比小屏幕还高
        if !words.rest.isEmpty { rows.append(Lacks.boxed([UI.label(words.rest, size: 13, width: inner - 20)], spacing: 0, width: inner, cap: room.text)) }
        if !made.isEmpty || !photos.isEmpty {
            func shape(_ p: Pic) -> CGFloat {
                guard let z = p.image?.size, z.width > 0, z.height > 0 else { return 0.75 }
                return z.height / z.width
            }
            let plan = PicturePlan(made: made.map(shape), photos: photos.map(shape), width: inner, height: room.pics)
            func block(_ head: String, _ list: [Pic], _ sizes: [NSSize], per: Int, hint: Bool) -> NSView {
                let pics = zip(list, sizes).map { p, z -> NSView in
                    let v = PictureView(image: p.image, width: z.width, height: z.height, fill: false)      // 照片也不裁：裁掉的那一块可能正是要对照的
                    if p.image != nil {
                        v.onClick = { [weak self] in self?.enlarge(p.file) }
                        v.setAccessibilityLabel("\(head)，点一下看大图")
                    }
                    return v
                }
                let lines = stride(from: 0, to: pics.count, by: per).map { UI.hstack(Array(pics[$0..<min($0 + per, pics.count)]), spacing: PicturePlan.gap, align: .top) }
                return UI.vstack([UI.fixed(UI.label(head + (hint ? " · 点图看大图" : ""), size: 11, weight: .medium, color: .secondaryLabelColor), height: PicturePlan.head - 6),
                                  UI.vstack(lines, spacing: PicturePlan.gap)], spacing: 6)
            }
            var blocks: [NSView] = []
            if !made.isEmpty { blocks.append(block("画出来的", made, plan.made, per: plan.madePer, hint: true)) }
            if !photos.isEmpty { blocks.append(block("你的照片", photos, plan.photos, per: plan.photoPer, hint: made.isEmpty)) }
            rows.append(plan.stacked ? UI.vstack(blocks, spacing: PicturePlan.apart) : UI.hstack(blocks, spacing: PicturePlan.between, align: .top))
        }
        if !q.needs.isEmpty {
            rows.append(note("每一张：点“复制提示词”，连同参考图一起交给你常用的画图应用，画好后把图拖回对应的格子里。"))
            // 给用户看中文动作名；不认识的写“第 N 张图”。内部名放在悬停提示里
            let shown = ActionNames.labels(q.needs.map { $0.name }, unknown: { _ in "" })
            var needRows: [NSView] = []
            for (i, n) in q.needs.enumerated() {
                let zone = DropZone(width: 230, height: 58)
                zone.done = n.present
                zone.text = n.present ? "✓ 放好了" : "把画好的图拖到这里"
                zone.sub = n.present ? "想换就再拖一张" : ""
                zone.onDrop = { [weak self] urls in
                    guard let self = self, let u = urls.first else { return }
                    self.dropError = self.center.dropImage(u, need: n.name) ?? ""
                    self.rebuild(onlyIfChanged: true)
                }
                let copy = UI.button("复制提示词") { [weak self] in
                    guard let self = self, !self.debug, let p = n.prompt, let t = try? String(contentsOf: p, encoding: .utf8) else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(t, forType: .string)
                }
                copy.isEnabled = n.prompt != nil
                let refs = UI.button("看参考图（\(n.refs.count)）") { [weak self] in
                    guard let self = self, !self.debug, !n.refs.isEmpty else { return }
                    NSWorkspace.shared.activateFileViewerSelecting(n.refs)
                }
                refs.isEnabled = !n.refs.isEmpty
                copy.controlSize = .small; refs.controlSize = .small
                copy.font = .systemFont(ofSize: 11); refs.font = .systemFont(ofSize: 11)
                let head = UI.label(shown[i].isEmpty ? "第 \(i + 1) 张图" : "第 \(i + 1) 张 · \(shown[i])", size: 13, weight: .medium)
                head.toolTip = "内部名：\(n.name)"
                let left = UI.vstack([head, UI.hstack([copy, refs], spacing: 6)], spacing: 6)
                let row = UI.hstack([left, UI.spring(), zone], spacing: 10)
                row.widthAnchor.constraint(equalToConstant: inner - (q.needs.count > 5 ? 16 : 0)).isActive = true
                needRows.append(row)
            }
            if needRows.count > 5 {
                // 十几张时窗口会比小屏幕还高：超过 5 张就放进一个能滚动的区域
                let list = UI.vstack(needRows, spacing: 10)
                let scroll = NSScrollView()
                scroll.translatesAutoresizingMaskIntoConstraints = false
                scroll.drawsBackground = false
                scroll.hasVerticalScroller = true
                scroll.autohidesScrollers = false
                let doc = FlippedView()
                doc.translatesAutoresizingMaskIntoConstraints = false
                doc.addSubview(list)
                scroll.documentView = doc
                NSLayoutConstraint.activate([
                    list.topAnchor.constraint(equalTo: doc.topAnchor), list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
                    list.bottomAnchor.constraint(equalTo: doc.bottomAnchor), doc.widthAnchor.constraint(equalToConstant: inner - 16),
                    scroll.widthAnchor.constraint(equalToConstant: inner), scroll.heightAnchor.constraint(equalToConstant: 5 * 58 + 4 * 10 + 20),
                ])
                rows.append(scroll)
                rows.append(note("共 \(needRows.count) 张，往下滚动看全。", color: UI.readable))
            } else {
                rows += needRows
            }
            if !dropError.isEmpty { rows.append(note(dropError, color: UI.red)) }
        }
        if q.needs.isEmpty {
            // 选择题也留一个：问的常常不止按钮上那几样（“另一侧的花纹有什么不同？”），没地方写就答不了
            let f = NSTextField(string: answerText)
            let who = q.options.filter { $0.wantsText }.map { "“\($0.label)”" }.joined(separator: "、")
            f.placeholderString = q.kind == "likeness" ? "觉得不像就写哪里不像，比如脸太圆、耳朵再尖一点" : who.isEmpty ? "还想补充的写在这里，再点下面的按钮（选填）" : "选\(who)的话，可以在这里说说哪里不对（选填）"
            f.delegate = self
            f.translatesAutoresizingMaskIntoConstraints = false
            f.widthAnchor.constraint(equalToConstant: inner).isActive = true
            answerField = f
            rows.append(f)
        }
        let allIn = q.needs.allSatisfy { $0.present }
        var opts: [NSView] = []
        for o in q.options {
            // 手动贴图的“都放好了”是这一页唯一要按的，给主按钮；“像 / 不像”两个等权，都不设默认，免得误按回车
            let b = UI.button(AddPetWindow.optionLabel(q, o), primary: !q.needs.isEmpty && o.id == "done") { [weak self] in self?.choose(q, o.id) }
            // 手动贴图：图没放齐之前不能说“都放好了”
            if !q.needs.isEmpty, o.id == "done", !allIn {
                b.isEnabled = false
                b.toolTip = "还有图没放进来"
            }
            opts.append(b)
        }
        if confirmDropText { rows.append(note("你写的意见只在重画时有用，确定继续？再点一次“\(q.options.first { !$0.wantsText }.map { AddPetWindow.optionLabel(q, $0) } ?? "像")”就继续，意见不会带过去。", color: UI.orange)) }
        if !q.needs.isEmpty, !allIn { rows.append(note("还差 \(q.needs.filter { !$0.present }.count) 张没放进来。")) }
        if !q.needs.isEmpty { rows.append(note("可以先关掉这个窗口，放好的图都留着。点“取消制作”才会把它们移进废纸篓。", color: UI.readable)) }
        if center.snap.interrupted { rows.append(note("终端窗口已经关了。你回答之后，会重新打开终端接着做。")) }
        rows.append(UI.fixed(NSView(), height: 2))
        rows.append(buttons(left: [cancelButton()], right: opts))
        return UI.vstack(rows, spacing: 10)
    }

    /// 按钮上的字：一般照 options 的 label；只有“像不像”这一种换成说得更清楚的，写回去的 choice 不变
    static func optionLabel(_ q: JobQuestion, _ o: JobQuestion.Option) -> String {
        guard q.kind == "likeness" else { return o.label }
        switch o.id {
        case "yes": return "像，继续做"
        case "no": return "不像，按上面说的重画"
        default: return o.label
        }
    }

    /// 点了一个选项
    private func choose(_ q: JobQuestion, _ id: String) {
        guard let o = q.options.first(where: { $0.id == id }) else { return }
        let typed = (answerField?.stringValue ?? answerText).trimmingCharacters(in: .whitespacesAndNewlines)
        // 写了意见又点“像”：说的和选的对不上，先提醒，由用户再点一次。别的问题写了什么都随回答带过去
        let drops = q.kind == "likeness" && !o.wantsText
        if drops, !typed.isEmpty, !confirmDropText {
            answerText = typed
            confirmDropText = true
            rebuild(onlyIfChanged: true)
            return
        }
        confirmDropText = false
        answerText = ""
        center.answer(q.id, choice: o.id, text: drops ? "" : typed)
    }

    /// 没做成时写的两句：why 是原因，制作工具自己写了就用它写的，不再说一遍；todo 是接着能怎么办，没有就不写
    /// disliked：主人说过不像。没说过的，照片没有问题，是没画好，就不叫他换照片
    static func advice(_ code: String, retryable: Bool = true, disliked: Bool = false) -> (why: String, todo: String) {
        let over = disliked ? "点“换照片”，放几张更清楚的正面和侧面全身照重新做，会好很多。用原来的照片重新画一次，有时也能成。"
                            : "点“用原照片重新做”，会从头再画一次。有更清楚的照片，也可以换了再做。"
        switch code {
        case "no_image_tool": return ("没找到能画图的工具。", "推荐改成手动贴图：不用再装别的，应用给提示词，你用平时的画图应用画好拖回来，得自己一张张画。不想动手就先放一只示例宠物。")
        case "not_logged_in": return ("画图工具还没登录。", "在终端里把它登录好，再点“继续”。")
        case "rate_limited": return ("画图太频繁，被限流了。", "过几分钟点“继续”，会从停下的地方接着做，画好的不会重画。")
        case "quota_used_up": return ("画图的额度用完了。", "等额度恢复后点“继续”，或者改成手动贴图。")
        case "image_refused": return ("画图服务不接受这些照片或描述。", "点“换照片”，换几张照片，备注也可以改，再重新做一次。")
        case "budget_reached": return ("已经画到这次的张数上限，没有再往下画。", over)
        case "photos_unusable": return ("照片看不清，或者没有一张拍到整个身体。", "")       // 制作工具会写清楚是哪里不行，只照登它那一句，不再加别的说法
        case "likeness_gave_up": return ("画了几次都没过关。", over)
        case "tools_missing": return ("缺少制作需要的工具。", retryable ? "补上以后点“继续”，会从停下的地方接着做。" : "")
        case "pack_invalid": return ("成品没通过最后的检查。", retryable ? "画好的都留着。可以点“继续”让它接着改；还是不行，就点“换照片”，放几张更清楚的重新做。" : "这份成品用不了。" + over)
        default: return ("出了点没预料到的问题。", retryable ? "点“继续”再试一次，画好的不会重画。" : "")
        }
    }

    /// 换几张照片就可能做成的几种失败，给“换照片”；原来的照片还用不用得上，分三种
    private enum SamePhotos {
        case useless        // 肯定不行，不给别的路
        case goOn           // 接着这个任务再试
        case startOver      // 重画的次数、画的张数都记在这个任务里，接着做还是停在同一处：另开一个从头画
    }
    private static let swapFor: [String: SamePhotos] = ["photos_unusable": .useless, "image_refused": .goOn, "pack_invalid": .goOn,
                                                        "likeness_gave_up": .startOver, "budget_reached": .startOver]

    private func buildFailed(_ j: Job) -> NSView {
        let s = center.snap
        // 成品没过检查：能接着改就接着改；不能了，也是从头再画一次
        let same = s.errorCode == "pack_invalid" && !s.retryable ? .startOver : AddPetWindow.swapFor[s.errorCode], swaps = same != nil, over = same == .startOver
        // 主按钮：成品没过检查时先试“继续”；主人没说过不像的，是没画好，用原来的照片重新做；别的能换照片的都先换照片
        let first = s.errorCode == "pack_invalid" && s.retryable || over && !s.disliked || !swaps
        // 两种替不了他，要请他自己去说一句“继续”：用户自己开的 agent；点了“继续”，可是它的窗口还开着（说完一轮就停在那里等人说话）
        let own = center.agentKind == "prepare"
        let say = !over && (center.stillOpen || own && first && s.retryable && s.errorCode != "no_image_tool")
        var (why, todo) = AddPetWindow.advice(s.errorCode, retryable: s.retryable, disliked: s.disliked)
        if say { todo = todo.replacingOccurrences(of: "点“继续”", with: "跟它说一句“继续”") }
        if !s.errorMessage.isEmpty { why = s.errorMessage }
        var rows: [NSView] = [header(j, "没做成：\(j.petName)", sub: s.stepTotal > 0 ? "停在第 \(s.stepIndex) 步，共 \(s.stepTotal) 步" + (s.stepTitle.isEmpty ? "" : " · \(s.stepTitle)") : ""), body(why)]
        if !todo.isEmpty { rows.append(note(todo)) }
        if !s.errorDetail.isEmpty, s.errorCode != "photos_unusable" {
            let d = NSButton(title: "详细信息", target: self, action: #selector(toggleDetail))
            d.bezelStyle = .disclosure
            d.setButtonType(.pushOnPushOff)
            d.title = ""
            d.state = showDetail ? .on : .off
            d.translatesAutoresizingMaskIntoConstraints = false
            rows.append(UI.hstack([d, UI.label("详细信息", size: 12, color: .secondaryLabelColor)], spacing: 4))
            if showDetail {
                let f = NSTextField(wrappingLabelWithString: String(s.errorDetail.prefix(1500)))
                f.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
                f.textColor = .secondaryLabelColor
                f.isSelectable = true
                f.preferredMaxLayoutWidth = inner
                f.translatesAutoresizingMaskIntoConstraints = false
                rows.append(f)
            }
        }
        if say {
            rows.append(own ? callout("去它的窗口说一句“继续”", "它是你自己打开的，\(appDisplayName)没法替你接着跑。")
                            : callout("去终端跟它说一句“继续”", "它还开着，停在刚才那个终端窗口里，所以没有另开一个。"))
        }
        if !sampleNote.isEmpty { rows.append(note(sampleNote, color: UI.doneText)) }
        for e in [jobError, center.launchError] where !e.isEmpty { rows.append(note(e, color: UI.red)) }
        rows.append(UI.fixed(NSView(), height: 2))
        // 左边是文字按钮（删掉、放在一边），右边是能让它做成的，主按钮只有一个
        if s.errorCode == "no_image_tool" {
            var left: [NSView] = [deleteLink()]
            if center.stillOpen { if !own { left.append(UI.link("去终端") { [weak self] in self?.toTerminal() }) } }
            else if s.retryable { left.append(UI.link("装好 Codex 了，再试一次") { [weak self] in self?.center.resume() }) }
            rows.append(buttons(left: left, right: [UI.button("先用示例宠物") { [weak self] in self?.useSampleFromJob() },
                                                    UI.button("改成手动贴图", primary: true) { [weak self] in self?.redoManual() }]))
            return UI.vstack(rows, spacing: 10)
        }
        var right: [NSView] = []
        if s.errorCode == "quota_used_up" {
            right.append(UI.button("先用示例宠物") { [weak self] in self?.useSampleFromJob() })
            right.append(UI.button("改成手动贴图") { [weak self] in self?.redoManual() })
        }
        // 接着做的那个：不是接着原来的任务做时，写清楚是用原来的照片
        var again: NSButton? = nil
        switch same {
        case .useless?: break
        case .startOver?: again = UI.button("用原照片重新做", primary: first) { [weak self] in self?.redo(source: j.source) }
        default:
            if !s.retryable || own { break }
            again = center.stillOpen ? UI.button("去终端", primary: first) { [weak self] in self?.toTerminal() }
                                     : UI.button(first ? "继续" : "用原照片再试", primary: first) { [weak self] in self?.center.resume() }
        }
        if let b = again, !first { right.append(b) }
        if swaps { right.append(UI.button("换照片", primary: !first) { [weak self] in self?.swapPhotos() }) }
        if let b = again, first { right.append(b) }
        if right.count < 2 { right.insert(closeButton(), at: 0) }
        rows.append(buttons(left: [deleteLink(), anotherLink()], right: right))
        return UI.vstack(rows, spacing: 10)
    }

    @objc private func toggleDetail() { showDetail.toggle(); rebuild(onlyIfChanged: true) }

    private func useSampleFromJob() {
        jobError = onSample?() ?? ""
        sampleNote = jobError.isEmpty ? "示例宠物已经放到桌面上了。它只有待机和打招呼两个动作。" : ""
        rebuild(onlyIfChanged: true)
    }

    private func redoManual() { redo(source: "manual") }

    /// 照原来填的表另开一个任务，从头做：照片拷过去，还让同一个 agent 来做；没做成的那个进废纸篓。source 是用什么办法画图
    private func redo(source: String) {
        guard let old = center.job else { return }
        do {
            let dir = try JobStore.clone(old, source: source, paths: center.paths)
            guard let j = Job(dir: dir) else { return }
            let agent = Prefs.shared.stringArray(forKey: "jobAgent." + old.id)
            center.deleteJob()
            center.adopt(j, launching: true)
            if let a = agent, a.count >= 2 { launch(kind: a[0], bin: a[1], codex: a.count > 2 ? a[2] : ""); return }
            _ = center.resume()
            stage = .job
            jobKey = ""
            rebuild()
        } catch {
            jobError = "\(error)"
            rebuild(onlyIfChanged: true)
        }
    }

    /// 成品 pet.json 里实际有哪些动作、写了缺哪些（动作不信 status 里说的）
    private func packActions(_ id: String) -> (have: Set<String>, missing: [ActionLack])? {
        let f = center.paths.pets.appendingPathComponent(id).appendingPathComponent("pet.json")
        guard let o = JobFile.readJSON(f), let rows = o["rows"] as? [[String: Any]] else { return nil }
        return (Set(rows.compactMap { $0["state"] as? String }), Lacks.parse(o["missing"]))
    }

    private func doneLacks() -> (have: Set<String>, lacks: [ActionLack])? {
        guard let j = center.job, let p = packActions(j.petID) else { return nil }
        return (p.have, Lacks.all(have: p.have, listed: p.missing, extra: center.snap.resultMissing))
    }

    private func buildDone(_ j: Job) -> NSView { Room.fit(709) { donePage(j, $0) } }       // 加上下边距和标题栏，1280×800 的屏幕放得下

    private func donePage(_ j: Job, _ room: Room) -> NSView {
        let s = center.snap
        let pic = PictureView(image: petImage?(j.petID), width: 72, height: 72, fill: false)
        let head = UI.hstack([pic, UI.vstack([UI.label("\(j.petName) 上桌面了", size: 17, weight: .semibold),
                                              UI.label("在菜单栏爪印的“宠物”里可以把它收起来、再叫出来，或者删掉。", size: 12, color: .secondaryLabelColor, width: inner - 90)], spacing: 4)], spacing: 14)
        var rows: [NSView] = [head]
        if let p = doneLacks() {
            rows.append(body("做好的动作：" + Lacks.made(pet?(j.petID).map(Lacks.played) ?? p.have)))
            rows += Lacks.views(p.lacks, have: p.have, style: j.style, width: inner, room: room, open: showDetail) { [weak self] in self?.toggleDetail() }
        }
        rows += OwnerNotes.views(OwnerNotes.fit(s.resultNotes, have: packActions(j.petID)?.have ?? Set(s.resultStates)), width: inner, room: room)
        if !s.reviewText.isEmpty {
            let r = s.reviewIndependent ? note(s.reviewText, color: UI.readable) : body(s.reviewText)
            if !s.reviewBy.isEmpty { r.toolTip = "检查的是：\(s.reviewBy)" }
            rows.append(r)
        }
        // 这一页关掉就不再出现，说清楚以后去哪里看
        if let p = pet?(j.petID), hasAbout?(p) == true { rows.append(note("以后想再看：点菜单栏的爪印，在“宠物”里选“\(AppDelegate.aboutTitle(p.displayName))…”。")) }
        rows.append(UI.fixed(NSView(), height: 2))
        rows.append(buttons(right: [UI.button("好", primary: true) { [weak self] in self?.window.performClose(nil) }]))
        return UI.vstack(rows, spacing: 10)
    }

    private func buildBadPack(_ j: Job) -> NSView {
        var rows: [NSView] = [header(j, "成品没通过检查", sub: j.petName), body("做是做完了，但成品有问题，没有放上桌面："), ]
        for p in center.importProblems.prefix(8) {
            let r = check(false, p)
            if let d = PackImport.detail[p] { r.toolTip = d }
            rows.append(r)
        }
        // 做完的任务再启动 agent 不会重新打包（job start 发现已经做完就直接返回），所以这里只有“再检查一次”这一件事
        rows.append(note("任务和已经画好的图都留着。如果是你动过成品里的文件，改回去后点“再检查一次”；否则这份成品用不了，删掉这个任务重新做一只。"))
        if !center.launchError.isEmpty { rows.append(note(center.launchError, color: UI.red)) }
        let again = UI.button("再检查一次", primary: true) { [weak self] in self?.center.retryImport() }
        rows.append(buttons(left: [deleteLink(), anotherLink()], right: [closeButton(), again]))
        return UI.vstack(rows, spacing: 10)
    }

    // MARK: 自测

    func debugForm(name: String?, species: String?, style: String?, notes: String?) {
        if stage != .form { stage = .form }
        if let n = name { draft.name = n }
        if let s = species { draft.species = s }
        if let s = style { draft.style = s }
        if let n = notes { draft.notes = n }
        rebuild()
    }
    func debugTag(_ i: Int, _ v: String) {
        guard i < draft.photos.count else { return }
        draft.photos[i].view = PhotoView(rawValue: v)
        badPhotos = 0
        formError = ""
        rebuild()
    }
    func debugGoto(_ s: String) {
        switch s {
        case "form": stage = .form; rebuild()
        case "preflight": goPreflight()
        case "job": stage = .job; jobKey = ""; rebuild()
        default: break
        }
    }
    func debugStart(source: String) { start(source: source) }
    func debugPrepare() { prepareOnly() }
    func debugSetText(_ t: String) { answerText = t; answerField?.stringValue = t; confirmDropText = false }
    /// 和真的点按钮走同一个函数
    func debugChoose(_ id: String) { if let q = center.snap.question { choose(q, id) } }
    func debugAgent(_ kind: String) { agentChoice = kind; rebuild() }
    func debugToggleDetail() { toggleDetail() }
    func debugRedoManual() { redoManual() }
    /// 真的点窗口里写着这几个字的按钮。返回 "" = 点到了
    func debugPress(_ t: String) -> String {
        func find(_ v: NSView?) -> [NSButton] {
            guard let v = v else { return [] }
            return ((v as? NSButton).map { $0.title == t ? [$0] : [] } ?? []) + v.subviews.flatMap { find($0) }
        }
        let all = find(window.contentView)
        guard all.count == 1, let b = all.first else { return "有 \(all.count) 个“\(t)”" }
        guard b.isEnabled else { return "“\(t)”现在不能点" }
        b.performClick(nil)
        return ""
    }
    func debugSwap() { swapPhotos() }
    func debugBack() { leaveForm() }
    func debugRemovePhoto(_ i: Int) { removePhoto(i) }
    func debugSample() { if stage == .job { useSampleFromJob() } else { useSample() } }
    func debugRebuild() { jobKey = ""; rebuild() }
    /// 窗口里现在所有的字、主按钮（自测用它核对文案和“每页一个主按钮”）
    static func texts(in v: NSView?) -> [String] {
        guard let v = v else { return [] }
        var out: [String] = []
        if let t = v as? NSTextField { out.append(t.stringValue.isEmpty ? (t.placeholderString ?? "") : t.stringValue) }
        else if let b = v as? NSButton, !b.title.isEmpty { out.append(b.title) }
        else if let d = v as? DropZone { out += [d.text, d.sub].filter { !$0.isEmpty } }
        else if let c = v as? ChoiceCard { out.append(c.accessibilityLabel() ?? "") }
        for s in v.subviews { out += texts(in: s) }
        return out
    }
    /// 窗口里能点开看大图的图，按画出来的先后
    static func pictures(in v: NSView?) -> [PictureView] {
        guard let v = v else { return [] }
        return ((v as? PictureView).map { $0.onClick == nil ? [] : [$0] } ?? []) + v.subviews.flatMap { pictures(in: $0) }
    }
    /// 每张图在窗口里占多宽多高、原图多宽多高：裁没裁一比就知道
    static func boxes(in v: NSView?) -> [[Double]] {
        pictures(in: v).map { p in
            let z = p.image?.size ?? .zero
            return [Double(p.box.width), Double(p.box.height), Double(z.width), Double(z.height)]
        }
    }
    /// 点第几张图：按它在窗口里的位置找到那张图，再走真的点击入口。空 = 点到了
    func debugPicture(_ i: Int) -> String {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let root = window.contentView else { return "没有窗口" }
        let all = AddPetWindow.pictures(in: root)
        guard i >= 0, i < all.count else { return "没有这张图" }
        let v = all[i], p = v.convert(NSPoint(x: v.box.midX, y: v.box.midY), to: nil)
        guard let hit = root.hitTest(root.superview?.convert(p, from: nil) ?? p), hit === v else { return "点不到这张图" }
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return "造不出点击" }
            if t == .leftMouseDown { hit.mouseDown(with: e) } else { hit.mouseUp(with: e) }
        }
        return ""
    }
    static func tips(in v: NSView?) -> [String] {
        guard let v = v else { return [] }
        return ((v as? NSTextField)?.toolTip.map { [$0] } ?? []) + v.subviews.flatMap { tips(in: $0) }
    }
    /// 进度条走到哪、一共多长（没有进度条、或者还说不出走到哪是空的）
    static func bar(in v: NSView?) -> [Double] {
        guard let v = v else { return [] }
        if let b = v as? NSProgressIndicator { return b.isIndeterminate ? [] : [b.doubleValue, b.maxValue] }
        return v.subviews.lazy.map { bar(in: $0) }.first { !$0.isEmpty } ?? []
    }
    static func primaries(in v: NSView?) -> [String] {
        guard let v = v else { return [] }
        var out: [String] = []
        if let b = v as? PrimaryButton { out.append(b.title) }
        for s in v.subviews { out += primaries(in: s) }
        return out
    }
    func debugState() -> [String: Any] {
        ["stage": "\(stage)", "view": stage == .job ? jobView().rawValue : "", "name": draft.name, "species": draft.species, "style": draft.style,
         "photos": draft.photos.map { $0.view?.rawValue ?? "" }, "blockers": draft.blockers.map { "\($0)" }, "missingFront": draft.missingFront,
         "bad": badPhotos, "hint": hintLabel?.stringValue ?? "", "next": nextButton?.isEnabled ?? false, "formError": formError,
         "preflight": pre.map { ["claude": $0.claude.found, "codex": $0.codex.found, "python": $0.python.found, "pythonPath": $0.python.path ?? "",
                                 "claudeVersion": $0.claude.version, "codexVersion": $0.codex.version, "pythonVersion": $0.python.version,
                                 "free": $0.freeBytes, "skill": $0.skill != nil, "skillVersion": $0.skill.map { $0.hasPrefix("/") ? SkillCheck.version(URL(fileURLWithPath: $0)) : "" } ?? "", "launcher": $0.launcher != nil, "canRun": $0.canRun,
                                 "imageTool": $0.hasImageTool, "testAgent": $0.testAgent != nil] as [String: Any] } ?? NSNull(),
         "swapping": swapping?.job ?? "", "confirmDropText": confirmDropText, "agentChoice": agentChoice ?? "", "defaultAgent": pre?.agent(prefer: agentChoice)?.kind ?? "",
         "maxImages": draft.maxImages, "texts": AddPetWindow.texts(in: window.contentView), "tips": AddPetWindow.tips(in: window.contentView), "primary": AddPetWindow.primaries(in: window.contentView), "bar": AddPetWindow.bar(in: window.contentView),
         "say": center.snap.say, "pictures": AddPetWindow.pictures(in: window.contentView).count, "enlarged": enlarged,
         "boxes": AddPetWindow.boxes(in: window.contentView), "size": [Double(window.frame.width), Double(window.frame.height)]]
    }
}
