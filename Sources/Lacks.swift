import AppKit

/// 缺的一个动作：哪个、为什么。来自成品 pet.json 的 missing（state、why、detail）和任务 status.json 的 result.missing
/// （再加给主人看的中文 label、text）。都是制作工具写的外来文字，只当纯文本、限长。格式见 README“缺的动作”。
/// 读的时候什么都容错：格式不对只丢掉那一处，不影响宠物加载。
struct ActionLack: Equatable {
    enum Why: String {
        case notPassed = "not_passed", notDrawn = "not_drawn", buildFailed = "build_failed", notSupported = "not_supported"
        case unknown        // 没写、不认识的原因，或者只在 status.json 里列了名字
        case unlisted       // 谁都没说缺，但应用要用的动作成品里确实没有（老的成品、示例宠物）
    }
    let state: String       // 原名（已经洗过）；空 = 没写是哪个动作
    let why: Why
    let detail: String      // 再细一点的说明：任务里写给主人的中文；没有那一份时才是成品 pet.json 里给 agent 看的英文。空 = 没有
    var label = "", text = ""   // status.json 里给主人看的中文动作名和原因；空 = 没给，用下面自己的说法

    var name: String { !label.isEmpty ? label : state.isEmpty ? "某个动作" : (ActionNames.zh(state) ?? "某个动作（\(state)）") }
}

enum Lacks {
    static let maxItems = 60, maxDetail = 200, maxName = 40, maxLabel = 24, maxText = 120

    /// 外来的文字：换行、控制字符、看不见的方向控制符都换成空格，连着的空格并成一个，再截短
    static func clean(_ s: String, max: Int) -> String {
        var out = String.UnicodeScalarView()
        var gap = false
        for u in s.unicodeScalars.prefix(Swift.max(4000, max * 2)) {
            if CharacterSet.controlCharacters.contains(u) || CharacterSet.whitespacesAndNewlines.contains(u) || CharacterSet.illegalCharacters.contains(u) { gap = !out.isEmpty; continue }
            if gap { out.append(" "); gap = false }
            out.append(u)
            if out.count > max { break }
        }
        return out.count <= max ? String(out) : String(String.UnicodeScalarView(out.prefix(max - 1))) + "…"
    }

    /// pet.json 的 missing、status.json 的 result.missing（对象的列表；旧的是只有名字的列表）都用它读。重复的只留第一条
    static func parse(_ raw: Any?) -> [ActionLack] {
        guard let list = raw as? [Any] else { return [] }
        var out: [ActionLack] = []
        for x in list.prefix(500) {
            let o: [String: Any]
            if let s = x as? String { o = ["state": s] } else if let d = x as? [String: Any], !d.isEmpty { o = d } else { continue }
            let state = clean(o["state"] as? String ?? "", max: maxName)
            if x is String, state.isEmpty { continue }
            let why = (o["why"] as? String).flatMap { [.unknown, .unlisted].contains(ActionLack.Why(rawValue: $0)) ? nil : ActionLack.Why(rawValue: $0) } ?? .unknown
            if out.contains(where: { key($0.state) == key(state) }) { continue }
            out.append(ActionLack(state: state, why: why, detail: clean(o["detail"] as? String ?? "", max: maxDetail),
                                  label: clean(o["label"] as? String ?? "", max: maxLabel), text: clean(o["text"] as? String ?? "", max: maxText)))
            if out.count >= maxItems { break }
        }
        return out
    }

    /// 同一个动作的不同叫法归成一个：走路不分左右；status 里可能写画图时的名字（wave8）
    private static let alias = ["running-left": "walk", "running-right": "walk", "wave": "waving", "work": "running", "working": "running",
                                "wait": "waiting", "jump": "jumping", "fail": "failed", "lie-down": "lie", "turn-to-side": "turn"]
    static func key(_ raw: String) -> String {
        if let a = alias[raw] { return a }
        var k = raw
        while let c = k.last, c.isNumber { k.removeLast() }
        return ActionNames.known(k) ? (alias[k] ?? k) : raw
    }

    /// 应用真的会播的动作（PetController.enterState）：干活播 running；等你回复、等你批准都播 waiting；
    /// 做完了播 jumping、出错了播 failed，这两个没有时改播 waiting；哪个都没有就安静坐着。没有走路素材就不走动。
    static let wanted = ["waving", "running", "waiting", "jumping", "failed", "walk"]

    /// 这只宠物到底缺哪些：以成品 pet.json 写的为准，中文说法和 pet.json 没写的说明从 status 里补；status 里多出来的补上，应用要用、成品里没有又没人提的也补上。
    /// 成品里其实有的不列（列了缺、图却在，照样会播）。应用要用的排前面，其余按原来的顺序。
    static func all(have states: Set<String>, listed: [ActionLack], extra: [ActionLack] = []) -> [ActionLack] {
        let have = Set(states.map(key))
        var out: [ActionLack] = []
        let listed = listed.map { l -> ActionLack in
            guard let e = extra.first(where: { key($0.state) == key(l.state) }) else { return l }
            // 任务里写了给主人看的原因：细节也只用写给主人的那一份，没写就是没有。成品里那份是英文和数字，说的还可能是另一个原因
            return ActionLack(state: l.state, why: l.why == .unknown ? e.why : l.why, detail: !e.text.isEmpty || l.detail.isEmpty ? e.detail : l.detail, label: e.label, text: e.text)
        }
        for l in listed + extra where !have.contains(key(l.state)) && !out.contains(where: { key($0.state) == key(l.state) }) { out.append(l) }
        for w in wanted where !have.contains(w) && !out.contains(where: { key($0.state) == w }) { out.append(ActionLack(state: w, why: .unlisted, detail: "")) }
        func rank(_ l: ActionLack) -> Int { wanted.firstIndex(of: key(l.state)) ?? wanted.count }
        return out.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map { $0.element }
    }

    static func reason(_ w: ActionLack.Why, style: String) -> String {
        switch w {
        case .notPassed: return "画了但没通过检查，先不放进来"
        case .notDrawn: return "还没画"
        case .buildFailed: return "拼的时候出了问题"
        case .notSupported: return (style == "chibi" ? "Q 版" : style == "realistic" ? "写实" : "这种画风") + "暂时还没有"
        case .unknown: return "没做出来"
        case .unlisted: return "这只还没有"
        }
    }

    /// 一条一行。制作工具给了中文原因的逐项写它的原话；没给的按 why 写，同一个原因的合成一行
    /// tip 是这一行里各个动作的细节（放悬停提示），没有就是空的
    static func lines(_ all: [ActionLack], style: String) -> [(text: String, tip: String)] {
        func tip(_ l: [ActionLack]) -> String { l.filter { !$0.detail.isEmpty }.prefix(8).map { "\($0.name)：\($0.detail)" }.joined(separator: "\n") }
        let lacks = all.filter { $0.text.isEmpty }
        let told = all.filter { !$0.text.isEmpty }.map { (text: "\($0.name)：\($0.text)", tip: tip([$0])) }
        var order: [ActionLack.Why] = [], names: [ActionLack.Why: [String]] = [:]
        for l in lacks {
            if names[l.why] == nil { order.append(l.why) }
            if !(names[l.why] ?? []).contains(l.name) { names[l.why, default: []].append(l.name) }
        }
        return told + order.map { w in
            let n = names[w]!
            return (text: n.prefix(8).joined(separator: "、") + (n.count > 8 ? "等 \(n.count) 个动作" : "") + "：" + reason(w, style: style), tip: tip(lacks.filter { $0.why == w }))
        }
    }

    /// 用到这些动作时会怎样，和真实的降级一致。不缺应用要用的动作时是空的
    static func fallback(have states: Set<String>, lacks: [ActionLack]) -> String {
        let have = Set(states.map(key)), lack = lacks.map { key($0.state) }.filter { wanted.contains($0) }
        let swapped = have.contains("waiting") ? lack.filter { $0 == "jumping" || $0 == "failed" } : []
        let sits = lack.filter { $0 != "walk" && !swapped.contains($0) }
        var s: [String] = []
        if !swapped.isEmpty { s.append(swapped.map { "“\(ActionNames.zh($0)!)”" }.joined(separator: "和") + "用“等你”的动作代替") }
        if !sits.isEmpty { s.append(sits.map { "“\(ActionNames.zh($0)!)”" }.joined() + "用到时它会坐着") }
        if lack.contains("walk") { s.append("它不会自己走动，可以拖着它换地方") }
        return s.isEmpty ? "" : s.joined(separator: "；") + "。"
    }

    /// 这只宠物的动作里应用真的会播的：配给会话状态和走路的那几个，加上闲着时随机播的。素材里有、但播不到的不拿来说
    static func played(_ p: Pet) -> Set<String> {
        Set(p.clips.keys.filter { $0 == "idle" || wanted.contains(key($0)) || p.ambient.contains($0) })
    }

    /// 已经有的动作的中文名。只做衔接的（转身、起身、回头看）不算；没有中文名的只报个数
    static func made(_ states: Set<String>) -> String {
        let keys = Set(states.map(key)).subtracting(["idle", "turn", "turn-to-sit", "turn-to-side-right", "turn-to-sit-right", "look-back", "get-up", "work-in", "work-out"])
        let rest = keys.subtracting(wanted).sorted()
        var names = ["待机"], odd = 0
        for k in wanted.filter(keys.contains) + rest {
            guard let z = ActionNames.zh(k) else { odd += 1; continue }
            if !names.contains(z) { names.append(z) }
        }
        return names.joined(separator: "、") + (odd > 0 ? "，另有 \(odd) 个小动作" : "")
    }

    /// 有不认识的原因、又没有中文说法、只带着说明时，“详情”一开始就展开，让主人直接看到原文；其余默认收起
    static func opensDetail(_ lacks: [ActionLack]) -> Bool { lacks.contains { $0.why == .unknown && $0.text.isEmpty && !$0.detail.isEmpty } }

    /// 界面上“缺的动作”那一块：一条一行，后面跟“详情”（有说明才有）。完成页和宠物信息共用
    static func views(_ lacks: [ActionLack], have: Set<String>, style: String, width: CGFloat, room: Room = .roomy, open: Bool, toggle: @escaping () -> Void) -> [NSView] {
        if lacks.isEmpty { return [UI.label("动作都齐了", size: 13, weight: .medium, color: UI.doneText)] }
        var out: [NSView] = [UI.label("缺的动作", size: 13, weight: .medium),
                             boxed(lines(lacks, style: style).map { line in
                                 let l = bullet(line.text, width: width - 20)
                                 if !line.tip.isEmpty { l.toolTip = line.tip }
                                 return l
                             }, spacing: 5, width: width, cap: room.list)]
        let how = fallback(have: have, lacks: lacks)
        if !how.isEmpty { out.append(UI.label(how, size: 12, color: UI.readable, width: width)) }
        let told = lacks.filter { !$0.detail.isEmpty }
        if told.isEmpty { return out }
        let d = UI.button("", toggle)
        d.setButtonType(.pushOnPushOff)
        d.bezelStyle = .disclosure
        d.state = open ? .on : .off
        d.setAccessibilityLabel("详情")
        out.append(UI.hstack([d, UI.label("详情", size: 12, color: UI.readable)], spacing: 4))
        guard open else { return out }
        // 写给主人的那种，上面那一行就是它写的，不用再说是谁的话
        out.append(boxed((told.contains { $0.text.isEmpty } ? [UI.label("制作工具留下的原话：", size: 11, color: UI.readable)] : []) + told.map { l in
            let t = UI.label("\(l.name)：\(l.detail)", size: 11, color: UI.readable, width: width - 20)
            t.isSelectable = true
            return t
        }, spacing: 6, width: width, cap: room.detail))
        return out
    }

    /// “· ”开头的一条；一行放不下时，下面几行和第一行的字对齐，不顶到圆点下面
    fileprivate static func bullet(_ s: String, width: CGFloat) -> NSTextField {
        let l = UI.label("· " + s, size: 13, width: width)
        let font = NSFont.systemFont(ofSize: 13), para = NSMutableParagraphStyle()
        para.headIndent = ("· " as NSString).size(withAttributes: [.font: font]).width
        l.attributedStringValue = NSAttributedString(string: "· " + s, attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
        return l
    }

    /// 竖着排一串；太高时放进能滚动的区域，窗口不会比小屏幕还高
    static func boxed(_ items: [NSView], spacing: CGFloat, width: CGFloat, cap: CGFloat) -> NSView {
        let list = UI.vstack(items, spacing: spacing)
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(list)
        NSLayoutConstraint.activate([list.topAnchor.constraint(equalTo: doc.topAnchor), list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
                                     list.bottomAnchor.constraint(equalTo: doc.bottomAnchor), doc.widthAnchor.constraint(equalToConstant: width - 16)])
        doc.layoutSubtreeIfNeeded()
        if doc.fittingSize.height <= cap { return doc }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = false
        scroll.scrollerStyle = .legacy          // 滚动条一直看得见（占右边留出的 16 点，不盖字），不然看不出下面还有
        scroll.verticalScroller?.controlSize = .small
        scroll.documentView = doc
        return UI.fixed(scroll, width: width, height: cap)
    }
}

/// 完成页、宠物信息里几块会变长的内容各能占多高，超过就在自己那一块里滚动
struct Room {
    let list: CGFloat, detail: CGFloat, notes: CGFloat, text: CGFloat, pics: CGFloat
    static let roomy = Room(list: 240, detail: 170, notes: 200, text: 260, pics: 380), tight = Room(list: 132, detail: 90, notes: 110, text: 110, pics: 320)

    /// 先按宽松的排；整页比 limit 还高（小屏幕放不下）就收紧了重排
    static func fit(_ limit: CGFloat, _ build: (Room) -> NSView) -> NSView {
        let v = build(.roomy)
        v.layoutSubtreeIfNeeded()
        return v.fittingSize.height <= limit ? v : build(.tight)
    }
}

/// 做成了、但主人该知道的事：status.json 的 result.notes，多半是复查时看到的细小毛病。约定是中文、一句一项、最多五句。
/// 也是外来文字：只当纯文本，洗掉换行和控制字符，空的、重复的不要。多写了照样留着，放不下就滚动。
enum OwnerNotes {
    static let maxItems = 20, maxText = 160

    static func parse(_ raw: Any?) -> [String] {
        var out: [String] = []
        let list: [Any] = (raw as? [Any]) ?? [raw as? String ?? ""]        // 只写了一句、没写成列表的也认
        for x in list.prefix(200) {
            let s = Lacks.clean(x as? String ?? "", max: maxText)
            if !s.isEmpty, !out.contains(s) { out.append(s) }
            if out.count >= maxItems { break }
        }
        return out
    }

    /// 照这只宠物实际会的动作留下说得着的。只有一侧照片的，制作工具会写“朝另一边走时用的是同样的花纹”；不会走路的从不转到另一边，这句就不说
    static func fit(_ notes: [String], have: Set<String>) -> [String] {
        if have.contains("walk") || have.contains("running-left") || have.contains("running-right") { return notes }
        return notes.filter { $0.range(of: "(朝|往|向)(另一边|另一侧|反方向|左边|右边|左侧|右侧|左|右)走", options: .regularExpression) == nil }
    }

    /// 和“缺的动作”分开的一块，一句一行；没有就什么都不显示
    static func views(_ notes: [String], width: CGFloat, room: Room) -> [NSView] {
        if notes.isEmpty { return [] }
        return [UI.label(notes.count == 1 ? "还有一点要告诉你" : "还有几点要告诉你", size: 13, weight: .medium),
                Lacks.boxed(notes.map { Lacks.bullet($0, width: width - 20) }, spacing: 5, width: width, cap: room.notes)]
    }
}

/// “关于<名字>”：一只宠物有哪些动作、缺哪些、为什么，还有做的时候留给主人的话。只给缺动作或者有话要说的宠物开
final class PetInfoWindow: NSObject {
    static let width: CGFloat = 460
    let window: PlainWindow
    private let debug = ProcessInfo.processInfo.environment["CATPETS_DEBUG"] == "1"
    private(set) var pet: Pet?
    private var lacks: [ActionLack] = [], notes: [String] = [], review = ""
    private var style = ""
    private var image: NSImage?
    private var open = false

    override init() {
        window = PlainWindow(contentRect: NSRect(x: 0, y: 0, width: PetInfoWindow.width, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init()
        window.isReleasedWhenClosed = false
        window.center()
    }

    func show(_ p: Pet, lacks l: [ActionLack], notes n: [String], review r: String, style s: String, image i: NSImage?) {
        pet = p; lacks = l; notes = n; review = r; style = s; image = i; open = Lacks.opensDetail(l)
        window.title = AppDelegate.aboutTitle(p.displayName)
        rebuild()
        if debug { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func toggle() { open.toggle(); rebuild() }

    private func page(_ p: Pet, _ room: Room) -> NSView {
        let inner = PetInfoWindow.width - 48, have = Set(p.clips.keys)
        let pic = PictureView(image: image, width: 72, height: 72, fill: false)
        var rows: [NSView] = [UI.hstack([pic, UI.label(p.displayName, size: 17, weight: .semibold, width: inner - 90)], spacing: 14),
                              UI.label("有的动作：" + Lacks.made(Lacks.played(p)), size: 13, width: inner)]
        rows += Lacks.views(lacks, have: have, style: style, width: inner, room: room, open: open) { [weak self] in self?.toggle() }
        rows += OwnerNotes.views(notes, width: inner, room: room)
        if !review.isEmpty { rows.append(UI.label(review, size: 12, color: UI.readable, width: inner)) }
        rows.append(UI.fixed(NSView(), height: 2))
        let foot = UI.hstack([UI.spring(), UI.button("好", primary: true) { [weak self] in self?.window.performClose(nil) }])
        foot.widthAnchor.constraint(equalToConstant: inner).isActive = true
        rows.append(foot)
        return UI.vstack(rows, spacing: 10)
    }

    private func rebuild() {
        guard let p = pet else { return }
        let v = Room.fit(709) { page(p, $0) }       // 加上下边距和标题栏，1280×800 的屏幕放得下
        let box = BackgroundView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 24), v.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -24),
            v.topAnchor.constraint(equalTo: box.topAnchor, constant: 20), v.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -18),
            box.widthAnchor.constraint(equalToConstant: PetInfoWindow.width),
        ])
        let top = window.frame.maxY, left = window.frame.minX
        window.contentView = box
        box.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width: PetInfoWindow.width, height: box.fittingSize.height))
        window.setFrameTopLeftPoint(NSPoint(x: left, y: top))
    }
}

extension AppDelegate {
    /// “关于朵拉…”；英文名前面空一格
    static func aboutTitle(_ name: String) -> String {
        let n = Lacks.clean(name, max: 24)
        return "关于" + (n.unicodeScalars.first?.isASCII == true ? " " : "") + n
    }

    /// 用照片做出来的宠物各是哪个任务做的：[宠物编号: 任务文件夹]。任务文件夹已经删了的不在里面
    func madeJobs() -> [String: URL] {
        var out: [String: URL] = [:]
        for id in ((try? FileManager.default.contentsOfDirectory(atPath: jobs.paths.jobs.path)) ?? []).sorted() where !id.hasPrefix(".") {
            let d = jobs.paths.job(id)
            if let p = JobFile.readJSON(d.appendingPathComponent("imported.json"))?["pet_id"] as? String { out[p] = d }
        }
        return out
    }

    /// 菜单里要不要给它“关于<名字>…”：缺动作、留了话，或者没有别的 AI 复查过
    func hasAbout(_ p: Pet, job: URL?) -> Bool {
        let l = lacks(of: p, job: job)
        return !l.list.isEmpty || !l.notes.isEmpty || !l.review.isEmpty && !l.checked
    }

    /// 这只宠物缺什么。做它的任务还在的话，把 status.json 里多列的也算上，并且知道留给主人的话、谁检查过和是哪种画风
    func lacks(of p: Pet, job: URL?) -> (list: [ActionLack], notes: [String], style: String, review: String, checked: Bool) {
        let res = job.flatMap { JobFile.readJSON($0.appendingPathComponent("status.json"))?["result"] as? [String: Any] }
        let have = Set(p.clips.keys), seen = res.map(ReviewLine.read)
        return (Lacks.all(have: have, listed: p.missing, extra: Lacks.parse(res?["missing"])), OwnerNotes.fit(OwnerNotes.parse(res?["notes"]), have: have),
                job.flatMap { Job(dir: $0)?.style } ?? "", seen?.text ?? "", seen?.independent ?? false)
    }

    @objc func aboutPet(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { showAbout(id) }
    }

    func showAbout(_ id: String) {
        guard let p = pets.first(where: { $0.id == id }) else { return }
        let l = lacks(of: p, job: madeJobs()[id])
        if petInfoWindow == nil { petInfoWindow = PetInfoWindow() }
        petInfoWindow?.show(p, lacks: l.list, notes: l.notes, review: l.review, style: l.style, image: bigThumb(id))
    }
}
