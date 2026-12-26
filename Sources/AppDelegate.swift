import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?      // 自测（CATPETS_HEADLESS=1）时不建：菜单栏不露爪印
    var pets: [Pet] = []
    var controllers: [String: PetController] = [:]
    /// 取消勾选后正在退场（播退场动作、渐隐）的猫：不再接会话，隐完就关
    private var leaving: [String: PetController] = [:]
    private let statusDot = NSView(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
    private var thumbs: [String: NSImage] = [:]
    let sessions = SessionManager()
    let interactions = Interactions()
    let debugTools = DebugTools()
    private let bubbleLayout = BubbleLayout()
    var server: HookServer!
    private var timer: Timer?
    static var warp = 1
    private var lastTick = CACurrentMediaTime()
    private var houseT: Double = 0
    private var napGuard: NSObjectProtocol?
    /// 自测：每一拍实际隔了多久（毫秒）、这一拍主线程干了多久
    static var tickGaps: [Double] = []
    static var tickWork: [Double] = []
    let defaults = Prefs.shared
    var hookStatus = ""                // 钩子配置的状态（installed interactive 11 这样的一行）
    /// “照片变桌宠”的任务
    lazy var jobs = JobCenter(petsDir: { [unowned self] in self.petsDir })
    var addPetWindow: AddPetWindow?
    var petInfoWindow: PetInfoWindow?
    var importWindow: ImportWindow?
    var welcomeWindow: WelcomeWindow?
    var jobHost: String?       // 哪只猫的气泡上挂着“正在做：<名字>”
    let debugOn = ProcessInfo.processInfo.environment["CATPETS_DEBUG"] == "1"

    private let sizes: [(String, Double)] = [("小", 0.5), ("中", 0.7), ("大", 0.9), ("特大", 1.2)]

    // MARK: 路径

    /// 素材文件夹：环境变量 > 菜单里选的 > 默认位置
    var petsDir: URL {
        if let e = ProcessInfo.processInfo.environment["CATPETS_DIR"], !e.isEmpty { return URL(fileURLWithPath: e) }
        if let p = defaults.string(forKey: "petsDir"), !p.isEmpty { return URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }
        let support = HookServer.supportDir.appendingPathComponent("pets", isDirectory: true)
        // 默认位置里没有宠物、而应用包里带了一份（build.sh 的 CATPETS_BUNDLE_PETS）时用包里的
        if let inner = Bundle.main.resourceURL?.appendingPathComponent("pets", isDirectory: true),
           FileManager.default.fileExists(atPath: inner.path),
           ((try? FileManager.default.contentsOfDirectory(atPath: support.path)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty {
            return inner
        }
        return support
    }

    // MARK: 设置

    private var scale: CGFloat {
        let v = defaults.double(forKey: "scale")
        return v > 0 ? CGFloat(v) : 0.7
    }
    /// “已关闭名单”：按宠物 id 记哪些不上桌面。只记关掉的，所以新加的宠物默认就是勾上的
    private var hidden: Set<String> {
        get { Set(defaults.stringArray(forKey: "hiddenPets") ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: "hiddenPets") }
    }
    private var paused: Bool {
        get { defaults.bool(forKey: "paused") }
        set { defaults.set(newValue, forKey: "paused") }
    }
    private var showLabels: Bool {
        get { defaults.object(forKey: "showBubbles") == nil ? true : defaults.bool(forKey: "showBubbles") }
        set { defaults.set(newValue, forKey: "showBubbles") }
    }
    /// 项目讨论串在这台电脑上开的后台会话，平时要不要也显示。默认显示；用户关过的照他的
    private var showBackground: Bool {
        get { defaults.object(forKey: "showBackground") == nil ? true : defaults.bool(forKey: "showBackground") }
        set { defaults.set(newValue, forKey: "showBackground") }
    }
    /// 气泡上写不写会话内容（会话名、用户说的话、Claude 最后那句）。关掉后只写项目名和状态，投屏时用
    var showTask: Bool {
        get { defaults.object(forKey: "showTask") == nil ? true : defaults.bool(forKey: "showTask") }
        set { defaults.set(newValue, forKey: "showTask") }
    }
    var bubblesOn: Bool {
        get { defaults.object(forKey: "bubbles") == nil ? true : defaults.bool(forKey: "bubbles") }
        set { defaults.set(newValue, forKey: "bubbles") }
    }

    // MARK: 启动

    static let showNote = Notification.Name("local.aiwander.catpets.show")
    private(set) var pokes = 0

    /// 已经有一份在跑了：让它露个脸，这一份直接退出（开发版自测要和桌面那份并存时设 CATPETS_ALLOW_MULTI=1）
    private func anotherIsRunning() -> Bool {
        guard ProcessInfo.processInfo.environment["CATPETS_ALLOW_MULTI"] != "1",
              let bid = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
            .filter { $0.processIdentifier != me && !$0.isTerminated }
        if others.isEmpty { return false }
        // 同一个应用包又开了一次，或者那一份占着同一个通道，才算“已经有一份”。
        // 只看 bundle id 不够：后台的自测版也是这个 id（用的是另外的通道），会让正式版一打开就退出
        let mine = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        return others.contains { $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == mine }
            || HookServer.isServed(HookServer.defaultPath)
    }

    /// 有人又启动了一次：猫挥挥手，菜单栏图标闪两下
    @objc private func poked() {
        pokes += 1
        for c in controllers.values { c.greet() }
        guard let b = statusItem?.button else { return }
        for i in 0..<4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18 * Double(i)) { b.highlight(i % 2 == 0) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if anotherIsRunning() {
            DistributedNotificationCenter.default().postNotificationName(AppDelegate.showNote, object: nil, userInfo: nil, deliverImmediately: true)
            NSLog("CatPets: 已经有一份在运行，这一份退出")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
            return
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(poked), name: AppDelegate.showNote, object: nil)
        let headless = ProcessInfo.processInfo.environment["CATPETS_HEADLESS"] == "1"
        if !headless { statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
        if let b = statusItem?.button {
            if #available(macOS 11.0, *), let img = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: appDisplayName) {
                img.isTemplate = true
                b.image = img
            } else {
                b.title = "🐾"
            }
            // 桌面上一只猫都没有、又有会话需要你时，爪印右上角亮一个小圆点
            statusDot.wantsLayer = true
            statusDot.layer?.cornerRadius = 3.5
            statusDot.layer?.borderWidth = 1
            statusDot.isHidden = true
            b.addSubview(statusDot)
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem?.menu = menu

        sessions.availablePets = { [weak self] in
            guard let self = self else { return [] }
            return self.pets.map { $0.id }.filter { self.controllers[$0] != nil }
        }
        sessions.onChange = { [weak self] petID in
            guard let self = self, let c = self.controllers[petID] else { return }
            c.setSession(self.sessions.session(forPet: petID))
            self.syncBubbles()
        }

        sessions.showBackground = { [weak self] in self?.showBackground ?? true }
        sessions.making = { [weak self] in self?.makingPet(in: $0) }
        sessions.hasPermission = { [weak self] in self?.interactions.firstPermission(for: $0) != nil }
        sessions.hasDraft = { [weak self] s in s.petID.flatMap { self?.controllers[$0]?.bubble.hasDraft(s.id) } ?? false }
        sessions.isHeld = { [weak self] s in s.petID.flatMap { self?.controllers[$0]?.bubble.holdsStill } ?? false }
        interactions.enabled = { [weak self] in self?.bubblesOn ?? false }
        sessions.onAnyChange = { [weak self] in self?.updateStatusDot() }
        interactions.onChange = { [weak self] in self?.syncBubbles() }
        interactions.onStopped = { [weak self] sid in self?.sessions.force(sid, state: .finished, stopping: false) }
        interactions.onDecided = { [weak self] sid, goesOn in
            guard let self = self else { return }
            // 后面还有待批准的就继续等批准
            if goesOn, self.interactions.firstPermission(for: sid) != nil { return }
            self.sessions.force(sid, state: goesOn ? .working : .finished)
        }

        server = HookServer(path: HookServer.defaultPath)
        server.onRequest = { [weak self] req, conn in
            if let self = self { self.route(req, conn) } else { conn.respond() }
        }
        server.start()
        try? FileManager.default.removeItem(atPath: stopFile)     // 上次异常退出留下的标记

        if debugOn, ProcessInfo.processInfo.environment["CATPETS_DEBUG_HIDDEN"] == "1" {
            // 自测：所有窗口全透明（不出现在屏幕上），画面照常算，用 /debug/render、/debug/snapshot 看
            PetController.hiddenForTest = true
            Bubble.hiddenForTest = true
            napGuard = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "catpets self-test")
        }
        // 欢迎窗口只给新用户：升级上来的老用户（已经有过设置）直接记成“看过了”
        if defaults.object(forKey: "welcomeDone") == nil {
            let old = ["posFix1", "scale", "hiddenPets", "petsDir", "showBubbles", "bubbles"].contains { defaults.object(forKey: $0) != nil }
            defaults.set(old, forKey: "welcomeDone")
        }
        reloadPets()
        if debugOn { debugTools.launch(app: self) }
        jobs.onChange = { [weak self] in
            self?.addPetWindow?.jobChanged()
            self?.syncBubbles()
        }
        jobs.onInstalled = { [weak self] id in self?.adoptNewPet(id) ?? false }
        jobs.restore()
        if pets.isEmpty, !defaults.bool(forKey: "welcomeDone") { showWelcome() }

        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.001
        PetController.occlusionPause = Prefs.shared.bool(forKey: "occlusionPause")
        watchScreen()
        watchMemory()
        if !debugOn { FrameCache.sweep(keep: Set(pets.compactMap { $0.sheets.first?.cacheDir.lastPathComponent })) }
        PetController.kick = { [weak self] in self?.kick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refreshHookStatus()
    }

    func applicationWillTerminate(_ notification: Notification) {
        interactions.cancelAll()       // 等着的钩子安静退出，回到终端
        addPetWindow?.quitting()
        try? FileManager.default.removeItem(atPath: stopFile)
        server.stop()
    }

    /// 屏幕锁了或显示器睡了：没人看，动画和气泡排版都停下（会话状态照常收，醒来接着播）。自测实例不停（它本来就在锁屏时跑）。
    private var screenOff = false
    private var mouseUntil: Double = 0
    private var lastMouse = CGPoint.zero
    /// 空闲时每拍隔多久；fullRate = 自测里关掉降拍
    static var idleStep = 0.1
    static var lowPower: Bool { if #available(macOS 12.0, *) { return ProcessInfo.processInfo.isLowPowerModeEnabled }; return false }
    static var fullRate = ProcessInfo.processInfo.environment["CATPETS_FULLRATE"] == "1"
    private var sleepWatch: [NSObjectProtocol] = []
    private var pressure: DispatchSourceMemoryPressure?
    private var pressureLean = 0
    private func setScreenOff(_ off: Bool) {
        screenOff = off
        sessions.away = off
        applyLean()
        if !off { kick() }
    }
    private func applyLean() {
        let v = screenOff ? 2 : pressureLean
        guard v != PetController.lean else { return }
        PetController.lean = v
        if v > 0 { controllers.values.forEach { $0.trimNow() } }
    }
    /// 系统说内存吃紧：少留预备帧；恢复正常后放回来
    private func watchMemory() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical, .normal], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self = self else { return }
            let e = src.data
            self.pressureLean = (e.contains(.warning) || e.contains(.critical)) ? 1 : 0
            self.applyLean()
        }
        src.resume()
        pressure = src
    }
    private func watchScreen() {
        guard !debugOn, sleepWatch.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter, dn = DistributedNotificationCenter.default()
        func on(_ c: NotificationCenter, _ n: String, _ off: Bool) {
            sleepWatch.append(c.addObserver(forName: Notification.Name(n), object: nil, queue: .main) { [weak self] _ in self?.setScreenOff(off) })
        }
        on(ws, NSWorkspace.screensDidSleepNotification.rawValue, true)
        on(ws, NSWorkspace.screensDidWakeNotification.rawValue, false)
        on(ws, NSWorkspace.sessionDidResignActiveNotification.rawValue, true)
        on(ws, NSWorkspace.sessionDidBecomeActiveNotification.rawValue, false)
        on(dn, "com.apple.screenIsLocked", true)
        on(dn, "com.apple.screenIsUnlocked", false)
    }

    /// 定时器平时每秒 60 次；没有东西要每拍更新时，改成“下一件事到点时再响”（最慢每秒 10 次），省掉空转的唤醒。
    /// 来了钩子事件、点了猫、开始新动作时 kick() 立刻响一次。
    private var nextWait: Double = 0
    private var slowTimer = false
    func kick() {
        guard slowTimer, let t = timer else { return }
        slowTimer = false
        t.fireDate = Date()
    }
    private var prevWait: Double = 0
    private var gateSkips = 0
    private func tick() {
        nextWait = 0
        let before = lastTick
        tickBody()
        if debugOn {
            // 该每拍都走的时候却隔了两拍以上：记下来（自测看有没有漏拍）
            if lastTick != before {
                let gap = lastTick - before
                if gap > 0.025, prevWait <= 0.02, PetController.missLog.count < 200 {
                    PetController.missLog.append("gap \(Int(gap * 1000))ms prevWait=\(Int(prevWait * 1000)) skips=\(gateSkips) slow=\(slowTimer)")
                }
                prevWait = nextWait
                gateSkips = 0
            } else { gateSkips += 1 }
        }
        guard let t = timer else { return }
        if nextWait > 0, !AppDelegate.fullRate {
            // 下一件事（多半是换帧）正好到点时响，不等 60 拍的格子：换帧比以前更准。
            // 定时器偶尔早响零点几毫秒，那一拍帧还没到点：过 1 毫秒再来，不退回去等一整格
            slowTimer = true
            t.fireDate = Date(timeIntervalSinceNow: max(nextWait, 0.001))
        } else if slowTimer {
            slowTimer = false
            t.fireDate = Date(timeIntervalSinceNow: 1.0 / 60.0)
        }
    }
    private func idleWait(_ now: Double) -> Double {
        if now < mouseUntil || !leaving.isEmpty || (debugOn && AppDelegate.warp > 1) { return 0 }
        var due = AppDelegate.idleStep
        for c in controllers.values { due = min(due, c.nextDue) }
        return due
    }

    private func tickBody() {
        let now = CACurrentMediaTime()
        let dt = min(now - lastTick, 0.125)
        PetController.refreshEnv(now: now)
        if screenOff {
            lastTick = now
            houseT += dt
            if houseT > 20 { houseT = 0; sessions.housekeeping(); syncBubbles() }
            nextWait = 1
            return
        }
        let mouse = PetController.mouseNow
        // 按需走拍：定时器还是每秒 60 次，但只有“有东西到点了”才往下做（换帧、走路、拖动、气泡和阴影在挪、鼠标在猫附近动）；
        // 其余的拍只做下面几个比较就返回。坐着不动时每秒约 10 拍。一有动静当拍恢复，点猫、拖猫、状态切换都不会变迟钝。
        var active = AppDelegate.fullRate || (debugOn && AppDelegate.warp > 1) || !leaving.isEmpty
        var moving = false
        var due = AppDelegate.idleStep
        for c in controllers.values {
            let d = c.nextDue
            if d <= 0 { active = true }
            if d < due { due = d }
            if c.needsFullRate { moving = true }
        }
        if !active, mouse != lastMouse {
            for c in controllers.values {
                if c.window.frame.insetBy(dx: -150, dy: -150).contains(mouse)
                    || (c.bubble.isVisible && c.bubble.frame.insetBy(dx: -80, dy: -80).contains(mouse)) { active = true; mouseUntil = now + 0.3; break }
            }
        }
        lastMouse = mouse
        if !active, now >= mouseUntil {
            // 到点的那一拍就做；坐着不动的 10 拍按“最接近 0.1 秒的那一拍”取，免得拖成 0.117 秒
            if now - lastTick + (due >= 0.03 ? 0.009 : 0.001) < due {
                nextWait = due - (now - lastTick)
                return
            }
        } else if !moving, !AppDelegate.fullRate, AppDelegate.lowPower {
            // 低电量模式：走路和拖动以外的动画每秒 30 拍
            if now - lastTick < 1.0 / 30 - 0.004 { return }
        }
        if debugOn {
            AppDelegate.tickGaps.append((now - lastTick) * 1000)
            if AppDelegate.tickGaps.count > 60000 { AppDelegate.tickGaps.removeFirst(30000); AppDelegate.tickWork.removeFirst(min(30000, AppDelegate.tickWork.count)) }
        }
        lastTick = now
        // 自测可以把时间调快（warp > 1）：一拍里按 1/60 秒连走几步，走的还是同一套逻辑
        let steps = debugOn ? max(AppDelegate.warp, 1) : 1
        for _ in 0..<steps {
            PetController.simClock += steps > 1 ? 1.0 / 60.0 : dt
            for c in leaving.values { c.update(dt: steps > 1 ? 1.0 / 60.0 : dt) }
            for c in controllers.values {
                c.update(dt: steps > 1 ? 1.0 / 60.0 : dt)
                c.releaseIfStuck()
                let over = c.dragging || c.pressed || c.hit(screenPoint: mouse)
                if c.window.ignoresMouseEvents == over {
                    c.window.ignoresMouseEvents = !over
                    if debugOn {
                        let f = c.window.frame
                        NSLog("catpets-mouse mouse=(%.1f,%.1f) pet=%@ hit=%d ignoresMouseEvents=%d window=(%.0f,%.0f,%.0f,%.0f) pos=(%.1f,%.1f)",
                              mouse.x, mouse.y, c.pet.id, over ? 1 : 0, c.window.ignoresMouseEvents ? 1 : 0, f.minX, f.minY, f.width, f.height, c.pos.x, c.pos.y)
                    }
                }
            }
            if debugOn, WalkAudit.on { WalkAudit.step(Array(controllers.values)) }
        }
        refreshElapsed()
        bubbleLayout.layout(Array(controllers.values), dt: dt, mouse: mouse)
        if debugOn { AppDelegate.tickWork.append((CACurrentMediaTime() - now) * 1000) }
        houseT += dt
        if houseT > 20 {
            houseT = 0
            sessions.housekeeping()
            syncBubbles()
        }
        nextWait = idleWait(now)
    }

    /// 气泡上的时长自己往前走。不另设定时器：主循环本来就在走的拍里看一眼，正摆着时长的气泡到了该变的那一刻才重写。
    /// 没有气泡在显示时长（没气泡、收成了胶囊、是列表、屏幕黑着）时什么也不做；再展开的那一拍补上。
    static var elapsedRefreshes = 0
    private func refreshElapsed() {
        guard controllers.values.contains(where: { $0.bubble.elapsedNext != nil }) else { return }
        let now = TaskTitle.clock
        guard controllers.values.contains(where: { $0.bubble.elapsedNext.map { $0 <= now } ?? false }) else { return }
        AppDelegate.elapsedRefreshes += 1
        syncBubbles()
    }

    // MARK: 钩子来的请求

    private func route(_ req: HookRequest, _ conn: HookConnection) {
        if req.method == "GET" {
            kick()
            if req.path.hasPrefix("/status") {
                conn.respond(sessions.statusJSON(extra: [
                    "bubbles": bubblesOn,
                    "pendingPermissions": interactions.permissions.count,
                ]))
            } else if debugOn, req.path.hasPrefix("/debug/") {
                conn.respond(debugTools.handle(req.path, app: self) ?? Data("{}".utf8))
            } else {
                conn.respond(Data("{}".utf8))
            }
            return
        }
        guard req.method == "POST",
              let ev = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] else {
            conn.respond()     // 读不懂就不做任何决定
            return
        }
        // Claude 说话时一秒能来十来段：不为每一段把主循环叫醒，句子真变了再说
        if (ev["hook_event_name"] as? String) != "MessageDisplay" { kick() }
        sessions.handle(event: ev, headers: req.headers, claudePid: claudeAncestor(of: conn.peerPid))
        interactions.handle(path: req.path, event: ev, conn: conn)
    }

    /// 每只猫头上该显示什么
    func syncBubbles() {
        updateStopFile()
        updateStatusDot()
        let names = projectLabels(sessions.sessions.values.filter { sessions.isShown($0) && $0.state != .quiet && !$0.muted })
        for (id, c) in controllers {
            let list = sessions.sessions(forPet: id)
            for s in list where s.stopping != interactions.stopFlags.contains(s.id) {
                s.stopping = interactions.stopFlags.contains(s.id)
            }
            // 空闲的会话不显示也不计数，全空闲就没有气泡。用户选了“不显示这个会话”的：平时不占行也不计数，等批准和出错时照样出现
            let shown = list.filter { !$0.muted || $0.state == .failed || interactions.firstPermission(for: $0.id) != nil }
            var rows = shown.filter { $0.state != .quiet || interactions.firstPermission(for: $0.id) != nil }
                .map { row($0, project: names[$0.id] ?? "") }
            // 鼠标正停在气泡上、或者正在打字：项目名先照原来的写，移开再换（见 Bubble.onRelease）
            if c.bubble.holdsStill, let old = c.bubble.spec?.rows {
                for i in rows.indices { if let o = old.first(where: { $0.sid == rows[i].sid }) { rows[i].project = o.project; rows[i].group = o.group } }
            }
            if !showLabels {
                // 关掉气泡后只留必须交互的批准
                rows = rows.filter { $0.isApproval }
            }
            if id == jobHostID(), showLabels, let jr = jobRow() { rows.append(jr) }
            if rows.count > 1 { rows = rows.map { $0.listed } }
            rows.sort { $0.rank > $1.rank }      // 稳定排序：同档保持“最近有动静的在前”
            guard let top = rows.first else { c.bubble.setSpec(nil); continue }
            var spec = BubbleSpec(rows: rows)
            spec.activity = sessions.sessions[top.sid]?.lastEvent.timeIntervalSinceReferenceDate ?? 0
            if top.kind == "failed" {
                spec.startExpanded = true
                spec.linger = 15
            } else if spec.isList {
                spec.linger = 0.8
            } else if top.kind == "waiting", top.hasBody {
                // 在问你：先展开 20 秒，没人理就收成小胶囊
                spec.startExpanded = true
                spec.linger = 20
            }
            c.bubble.setSpec(spec)
        }
    }

    /// 有人点了“停止”时放一个标记文件。PreToolUse 钩子平时只看这个文件在不在，
    /// 不在就立刻退出，连应用都不连，所以平时几乎不增加延迟。
    private var stopFile: String { ((server.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent("stop-pending") }
    private var stopFileShown = false

    private func updateStopFile() {
        let want = !interactions.stopFlags.isEmpty
        if want == stopFileShown { return }
        stopFileShown = want
        if want { FileManager.default.createFile(atPath: stopFile, contents: nil, attributes: [.posixPermissions: 0o600]) }
        else { try? FileManager.default.removeItem(atPath: stopFile) }
    }

    // MARK: 猫

    func reloadPets() {
        for c in controllers.values { c.close() }
        for c in leaving.values { c.close() }
        controllers.removeAll()
        leaving.removeAll()
        thumbs.removeAll()
        pets = Pet.loadAll(from: petsDir)
        for p in pets where !hidden.contains(p.id) { show(p) }
        defaults.set(true, forKey: "posFix1")
        sessions.assign()
        syncAll()
    }

    @discardableResult
    private func show(_ p: Pet) -> PetController? {
        guard controllers[p.id] == nil else { return nil }
        var position: CGPoint? = nil
        if let arr = defaults.array(forKey: "pos." + p.id) as? [Double], arr.count == 2 {
            position = CGPoint(x: arr[0], y: arr[1])
        } else {
            position = PetController.defaultPosition(index: pets.firstIndex { $0.id == p.id } ?? 0)
        }
        // 0.2 及以前存的位置可能比屏幕上看到的高（窗口被系统压在菜单栏下）；只换算一次
        let legacy = !defaults.bool(forKey: "posFix1")
        let c = PetController(pet: p, scale: scale, position: position, legacyPosition: legacy)
        if c.migratedPosition, defaults.object(forKey: "pos." + p.id) != nil {
            defaults.set([Double(c.pos.x), Double(c.pos.y)], forKey: "pos." + p.id)
        }
        c.paused = paused
        c.neighbors = { [weak self] in self.map { Array($0.controllers.values) } ?? [] }
        c.onMoved = { [weak self] c in self?.defaults.set([Double(c.pos.x), Double(c.pos.y)], forKey: "pos." + c.pet.id) }
        c.onClick = { [weak self] c in self?.clicked(c) }
        c.onRightClick = { [weak self] c, ev in self?.rightClicked(c, ev) }
        c.bubble.onDecision = { [weak self] id, d in self?.interactions.decide(id: id, d) }
        c.bubble.onReply = { [weak self] sid, text in self?.replyViaTerminal(sid: sid, text: text) ?? ReplyOutcome() }
        c.bubble.onRowMenu = { [weak self] sid, ev, view in
            guard let self = self, let m = self.rowMenu(sid: sid) else { return }
            NSMenu.popUpContextMenu(m, with: ev, for: view)
        }
        c.bubble.onRelease = { [weak self] in self?.syncBubbles() }
        c.bubble.onTerminal = { [weak self] sid in
            if sid.hasPrefix("job:") { self?.showAddPet(); return }
            if let self = self, let s = self.sessions.sessions[sid], !self.go(s) { self.tell(sid, "没找到这个会话的窗口") }
        }
        c.bubble.onRead = { [weak self] sid in self?.sessions.seen(sid, after: 0) }
        controllers[p.id] = c
        return c
    }

    // MARK: 需要你的会话（桌面上没有猫时靠菜单栏提醒）

    /// 没有猫接手的会话里，等你批准、等你回复、做完了、出错了的那些（最要紧的在前）
    var orphanAttention: [Session] {
        sessions.sessions.values.filter { s in
            s.petID == nil && sessions.isShown(s) && (interactions.firstPermission(for: s.id) != nil
                               || s.state == .approval || s.state == .waiting || s.state == .done || s.state == .failed)
        }.sorted { a, b in
            if a.state.rank != b.state.rank { return a.state.rank > b.state.rank }
            return a.lastEvent > b.lastEvent
        }
    }

    /// 小圆点：nil 不亮；"red" 有出错的；"orange" 有等你的
    var statusDotKind: String? {
        guard controllers.isEmpty else { return nil }
        let list = orphanAttention
        if list.isEmpty { return nil }
        return list.contains { $0.state == .failed && interactions.firstPermission(for: $0.id) == nil } && !list.contains { $0.state != .failed } ? "red" : "orange"
    }

    /// 刚点过、要在那一条里说一声的话（见 tell）
    var notes: [String: (text: String, until: Date)] = [:]

    private func updateStatusDot() {
        guard let b = statusItem?.button else { return }
        let kind = statusDotKind
        statusDot.isHidden = kind == nil
        guard let k = kind else { b.toolTip = nil; return }
        statusDot.layer?.backgroundColor = (k == "red" ? NSColor.systemRed : NSColor.systemOrange).cgColor
        statusDot.layer?.borderColor = NSColor.black.withAlphaComponent(0.25).cgColor
        let bb = b.bounds
        statusDot.frame = NSRect(x: bb.maxX - 9, y: b.isFlipped ? bb.minY + 3 : bb.maxY - 10, width: 7, height: 7)
        b.toolTip = "有 \(orphanAttention.count) 个会话需要你"
    }

    private func sessionLabel(_ s: Session) -> String {
        interactions.firstPermission(for: s.id) != nil ? "要你批准" : s.label
    }

    // MARK: 头像（菜单里用）：待机第 0 帧，裁掉透明边，缩到 18 点高

    func thumb(_ p: Pet) -> NSImage? {
        if let t = thumbs[p.id] { return t }
        guard let idle = p.clips["idle"], let o = idle.origins.first else { return nil }
        let sh = idle.sheet
        let url = sh.url2x ?? sh.url1x
        // 一般 idle 是单独一张小图；整只猫挤在一张大图里的素材太大，不为一个头像整张解开
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0, size < 40_000_000,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let k = CGFloat(img.width) / CGFloat(max(sh.unitW, 1))
        let cellRect = CGRect(x: o.x * k, y: o.y * k, width: idle.cell.width * k, height: idle.cell.height * k).integral
        guard let cell = img.cropping(to: cellRect) else { return nil }
        // 量不透明的范围
        let w = cell.width, h = cell.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cell, in: CGRect(x: 0, y: 0, width: w, height: h))
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] > 24 {
            if x < x0 { x0 = x }; if x > x1 { x1 = x }; if y < y0 { y0 = y }; if y > y1 { y1 = y }
        } }
        guard x1 >= x0, y1 >= y0, let cut = cell.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)) else { return nil }
        let ph: CGFloat = 18, pw = (ph * CGFloat(cut.width) / CGFloat(cut.height)).rounded()
        let out = NSImage(size: NSSize(width: pw, height: ph), flipped: false) { r in
            NSGraphicsContext.current?.imageInterpolation = .high
            NSGraphicsContext.current?.cgContext.draw(cut, in: r)
            return true
        }
        thumbs[p.id] = out
        return out
    }

    func syncAll() {
        for (id, c) in controllers { c.setSession(sessions.session(forPet: id)) }
        syncBubbles()
    }

    /// 去这个会话（去哪里见 Place），做完的去看过就收走。没有地方可去时返回 false
    @discardableResult
    func go(_ s: Session) -> Bool {
        let went = open(s.place)
        if went { sessions.seen(s.id) }
        return went
    }
    private func open(_ p: Place) -> Bool {
        let id = p.link == nil ? p.bundle : Place.claude
        if debugOn { return DebugTools.went(p) }        // 自测实例不抢前台，只记下来
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first
        let conf = NSWorkspace.OpenConfiguration()
        if let link = p.link, let app = running?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.open([link], withApplicationAt: app, configuration: conf, completionHandler: nil)
        } else if let app = running?.bundleURL {
            // 只叫它 activate 的话，macOS 14 起可能不理（我们自己不是当前应用），所以再按“打开这个应用”的路子叫一次
            NSWorkspace.shared.openApplication(at: app, configuration: conf, completionHandler: nil)
        } else if let page = p.page { return NSWorkspace.shared.open(page) } else { return false }
        running?.activate(options: [.activateAllWindows])
        return true
    }

    /// 点了却没有地方可去：在那一条里写几秒钟，免得像是没点到。做完的说完也就收走
    func tell(_ sid: String, _ text: String) {
        notes[sid] = (text, Date().addingTimeInterval(4))
        syncBubbles()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.1) { [weak self] in
            guard let self = self, let n = self.notes[sid], n.until <= Date() else { return }
            self.notes[sid] = nil
            self.syncBubbles()
            self.sessions.seen(sid, after: 0)
        }
    }

    /// 回复用的剪贴板。自测实例用自己的一块，绝不动系统剪贴板
    var replyPasteboard: NSPasteboard { debugOn ? NSPasteboard(name: NSPasteboard.Name("local.aiwander.catpets.selftest")) : .general }

    /// 气泡里点了“复制并去终端 / 去终端回复”：有字就放进剪贴板，然后切到这个会话。
    /// 不模拟按键，粘贴和回车由用户自己来；只有这次点击会写剪贴板。
    func replyViaTerminal(sid: String, text: String) -> ReplyOutcome {
        var out = ReplyOutcome()
        guard let s = sessions.sessions[sid] else { return out }
        if !text.isEmpty {
            let pb = replyPasteboard
            pb.clearContents()
            out.copied = pb.setString(text, forType: .string)
        }
        out.wentToTerminal = open(s.place)
        // 气泡上还要写几秒提示的，写完再收；字还留在框里的不收（见 hasDraft）
        sessions.seen(sid, after: out.wentToTerminal && !out.copied ? SessionManager.clickGrace : Bubble.hintTime + 0.2)
        return out
    }

    private func clicked(_ c: PetController) {
        if AppDelegate.debugRightClicks != nil { AppDelegate.debugClicks.append(c.pet.id); return }
        guard let s = c.session else { c.greet(); return }
        if !go(s) { c.greet() }
    }

    /// 自测：右键只计数、不真的弹菜单（测试实例的窗口是透明的，菜单却会真的出现在屏幕上）
    static var debugRightClicks: [String]?
    static var debugClicks: [String] = []

    private func rightClicked(_ c: PetController, _ ev: NSEvent) {
        if AppDelegate.debugRightClicks != nil { AppDelegate.debugRightClicks?.append(c.pet.id); return }
        let m = catMenu(c)
        NSMenu.popUpContextMenu(m, with: ev, for: c.menuView)
    }

    /// 右键点猫的菜单：这只猫自己的操作（停止、去那个会话）在最上面，下面接爪印菜单的全部内容
    func catMenu(_ c: PetController) -> NSMenu {
        let m = NSMenu()
        let list = sessions.sessions(forPet: c.pet.id)
        let names = projectLabels(Array(sessions.sessions.values))
        func name(_ s: Session) -> String { menuName(s, names) }
        if list.isEmpty {
            m.addItem(disabled("\(c.pet.displayName) 现在没有会话"))
        } else {
            let canStop = hookStatus.hasPrefix("installed interactive")
            let working = list.filter { $0.state == .working && !$0.stopping && $0.source.canStop }
            if working.count == 1 {
                let it = action("停止任务（下次用工具前生效）", #selector(stopSession(_:)))
                it.representedObject = working[0].id
                it.isEnabled = canStop
                m.addItem(it)
            } else if working.count > 1 {
                let it = NSMenuItem(title: "停止任务（下次用工具前生效）", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for s in working {
                    let x = action(name(s), #selector(stopSession(_:)))
                    x.representedObject = s.id
                    x.isEnabled = canStop
                    sub.addItem(x)
                }
                sub.autoenablesItems = false
                it.submenu = sub
                m.addItem(it)
            }
            if list.count == 1 {
                let t = action(list[0].place.title(), #selector(terminalFromMenu(_:)))
                t.representedObject = list[0].id
                t.isEnabled = list[0].place.exists
                m.addItem(t)
            } else {
                // 有的在终端、有的在 Claude 里时，上一层两边都说得通
                let words = Set(list.filter { $0.place.exists }.map { $0.place.title() })
                let it = NSMenuItem(title: words.count == 1 ? words.first! : "去哪个会话", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                sub.autoenablesItems = false
                for s in list {
                    let x = action("\(name(s)) · \(s.label)", #selector(terminalFromMenu(_:)))
                    x.representedObject = s.id
                    x.isEnabled = s.place.exists
                    sub.addItem(x)
                }
                it.submenu = sub
                m.addItem(it)
            }
        }
        // 不想看的会话（比如后台自己在跑的）：只藏这一个，等批准和出错时照样出现
        let canMute = list.filter { !$0.muted }
        if canMute.count == 1 {
            let t = action(AppDelegate.muteTitle, #selector(muteSession(_:)))
            t.representedObject = canMute[0].id
            m.addItem(t)
        } else if canMute.count > 1 {
            let it = NSMenuItem(title: "不显示会话", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for s in canMute {
                let x = action("\(name(s)) · \(s.label)", #selector(muteSession(_:)))
                x.representedObject = s.id
                sub.addItem(x)
            }
            it.submenu = sub
            m.addItem(it)
        }
        // 下面和菜单栏爪印菜单是同一套（同一个 fillMenu）
        m.addItem(.separator())
        fillMenu(m)
        return m
    }

    static let muteTitle = "不显示这个会话"
    /// 在列表的一行上点右键出来的菜单（制作任务那一行没有）
    func rowMenu(sid: String) -> NSMenu? {
        guard sessions.sessions[sid] != nil else { return nil }
        let m = NSMenu()
        let t = action(AppDelegate.muteTitle, #selector(muteSession(_:)))
        t.representedObject = sid
        m.addItem(t)
        return m
    }

    @objc private func muteSession(_ sender: NSMenuItem) {
        guard let sid = sender.representedObject as? String else { return }
        setMuted(sid: sid, true)
    }

    @objc private func unmuteAll() {
        for s in sessions.sessions.values { s.muted = false }
        syncAll()
    }

    func setMuted(sid: String, _ on: Bool) {
        guard let s = sessions.sessions[sid] else { return }
        s.muted = on
        syncAll()
    }

    @objc private func stopSession(_ sender: NSMenuItem) {
        guard let sid = sender.representedObject as? String else { return }
        interactions.requestStop(sid: sid)
    }

    @objc private func terminalFromMenu(_ sender: NSMenuItem) {
        guard let sid = sender.representedObject as? String, let s = sessions.sessions[sid] else { return }
        go(s)
    }

    // MARK: 菜单

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        fillMenu(menu)
    }

    /// 爪印菜单的内容。右键点猫的菜单也用它，所以两处永远一样
    func fillMenu(_ menu: NSMenu) {
        let names = projectLabels(Array(sessions.sessions.values))
        // 桌面上没有猫时：需要你的会话列在最上面，点了去那个会话
        if controllers.isEmpty {
            let need = orphanAttention
            if !need.isEmpty {
                menu.addItem(disabled("需要你处理（\(need.count)）"))
                for s in need {
                    let x = action("\(menuName(s, names)) · \(sessionLabel(s))", #selector(terminalFromMenu(_:)))
                    x.representedObject = s.id
                    x.indentationLevel = 1
                    menu.addItem(x)
                }
                menu.addItem(.separator())
            }
            if !pets.isEmpty {
                let other = sessions.sessions.values.filter { sessions.isShown($0) }.count - need.count
                menu.addItem(disabled(other > 0 ? "桌面上没有宠物，另有 \(other) 个会话在跑" : "桌面上没有宠物（在“宠物”里勾选）"))
            }
        }

        // 宠物：多选，勾上的在桌面上
        let petsItem = NSMenuItem(title: "宠物", action: nil, keyEquivalent: "")
        let petsMenu = NSMenu()
        if pets.isEmpty { petsMenu.addItem(disabled("素材文件夹里还没有宠物")) }
        for p in pets {
            let it = NSMenuItem(title: p.displayName, action: #selector(togglePet(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = p.id
            it.image = thumb(p)
            it.state = controllers[p.id] != nil ? .on : .off
            petsMenu.addItem(it)
        }
        petsMenu.addItem(.separator())
        // 缺动作、或者做的时候留了话的宠物，各给一个看详情的入口；没什么要说的不出现
        let made = madeJobs()
        let telling = pets.filter { hasAbout($0, job: made[$0.id]) }
        for p in telling {
            let it = action(AppDelegate.aboutTitle(p.displayName) + "…", #selector(aboutPet(_:)))
            it.representedObject = p.id
            petsMenu.addItem(it)
        }
        if !telling.isEmpty { petsMenu.addItem(.separator()) }
        // 这一版应用里没带制作工具：不摆一个点了也做不成的入口
        if canMakePets { petsMenu.addItem(action("添加宠物…", #selector(showAddPet))) }
        // 没拿真的 Codex 宠物试过之前，给用户装的版本先不放这个入口（build.sh 的 CATPETS_HIDE_IMPORT=1）；导入过的照样在“删除宠物”里
        if Bundle.main.object(forInfoDictionaryKey: "CatPetsHideImport") as? Bool != true {
            petsMenu.addItem(action("导入 GPT 宠物…", #selector(showImport)))
        }
        if JobPaths.samplePet != nil, !pets.contains(where: { $0.id == sampleID }) {
            petsMenu.addItem(action("放一只示例宠物", #selector(sampleFromMenu)))
        }
        if let it = removeMenu() { petsMenu.addItem(it) }
        petsMenu.addItem(action("打开素材文件夹", #selector(openPetsDir)))
        petsMenu.autoenablesItems = false
        petsItem.submenu = petsMenu
        menu.addItem(petsItem)
        if let j = jobs.job {
            let what = jobs.active ? "正在做：\(j.petName) · \(jobs.stepLine)" : (jobs.snap.phase == .done ? "做好了：\(j.petName)" : "没做成：\(j.petName)")
            menu.addItem(action(what, #selector(showAddPet)))
        }

        // 每只猫手上的会话
        for p in pets where controllers[p.id] != nil {
            let list = sessions.sessions(forPet: p.id)
            if list.isEmpty { continue }
            menu.addItem(disabled("\(p.displayName)（\(list.count) 个会话）"))
            for s in list {
                let x = action("\(menuName(s, names)) · \(sessionLabel(s))", #selector(terminalFromMenu(_:)))
                x.representedObject = s.id
                x.indentationLevel = 1
                menu.addItem(x)
            }
        }
        menu.addItem(.separator())

        let sizeItem = NSMenuItem(title: "大小", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (name, v) in sizes {
            let it = NSMenuItem(title: name, action: #selector(setSize(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = v
            it.state = abs(Double(scale) - v) < 0.01 ? .on : .off
            sub.addItem(it)
        }
        sizeItem.submenu = sub
        menu.addItem(sizeItem)

        let mutedCount = sessions.sessions.values.filter { $0.muted }.count
        if mutedCount > 0 { menu.addItem(action("恢复显示 \(mutedCount) 个隐藏的会话", #selector(unmuteAll))) }
        let pauseItem = NSMenuItem(title: "暂停走动", action: #selector(togglePause), keyEquivalent: "")
        pauseItem.target = self
        pauseItem.state = paused ? .on : .off
        menu.addItem(pauseItem)

        let labelItem = NSMenuItem(title: "显示气泡", action: #selector(toggleLabels), keyEquivalent: "")
        labelItem.target = self
        labelItem.state = showLabels ? .on : .off
        menu.addItem(labelItem)

        let hidden = sessions.hiddenBackground
        let backItem = NSMenuItem(title: hidden > 0 ? "显示讨论串的后台会话（藏着 \(hidden) 个）" : "显示讨论串的后台会话", action: #selector(toggleBackground), keyEquivalent: "")
        backItem.target = self
        backItem.state = showBackground ? .on : .off
        backItem.toolTip = "Claude 项目里的讨论串在这台电脑上开的会话。取消后只在要你批准、问你问题、登录或额度出问题时才出现"
        menu.addItem(backItem)

        let taskItem = NSMenuItem(title: "气泡显示任务内容", action: #selector(toggleTask), keyEquivalent: "")
        taskItem.target = self
        taskItem.state = showTask ? .on : .off
        taskItem.toolTip = "关掉后气泡只写项目名和状态，不显示会话名、你说的话和 Claude 的回复（投屏时用）"
        menu.addItem(taskItem)

        menu.addItem(action("把宠物叫回屏幕右下角", #selector(resetPositions)))
        menu.addItem(.separator())

        // Claude 联动
        let n = sessions.sessions.count
        let installed = hookStatus.hasPrefix("installed")
        let interactive = hookStatus.hasPrefix("installed interactive")
        if let err = server.errorText {
            menu.addItem(disabled("联动通道打不开：\(err)"))
        } else if installed {
            menu.addItem(disabled(n > 0 ? "Claude Code 联动：已开，\(n) 个会话" : "Claude Code 联动：已开，暂无会话"))
        } else {
            menu.addItem(disabled("Claude Code 联动：未安装"))
        }
        let bubbleItem = NSMenuItem(title: "气泡里批准和回复", action: #selector(toggleBubbles), keyEquivalent: "")
        bubbleItem.target = self
        bubbleItem.state = (bubblesOn && interactive) ? .on : .off
        bubbleItem.isEnabled = interactive
        menu.addItem(bubbleItem)
        var hookItems: [NSMenuItem] = []
        if installed && !interactive {
            hookItems.append(action("升级联动配置（启用气泡批准、回复、停止）", #selector(installHooks)))
        } else if installed && hookStatus.hasSuffix(" legacy") {
            // 以前的写法每次要起 sh 和 curl；点一下换成直接启动的新写法（先备份，原来的脚本留着）
            // 新写法里也带上了 MessageDisplay（气泡写 Claude 说到哪），一次点完
            hookItems.append(action("升级联动配置（钩子更快）", #selector(installHooks)))
        } else if installed && hookStatus.hasSuffix(" missing") {
            hookItems.append(action("升级联动配置（还差一项：写出 Claude 说到哪）", #selector(installHooks)))
        }
        if installed {
            hookItems.append(action("移除 Claude Code 联动配置", #selector(uninstallHooks)))
        } else {
            hookItems.append(action("安装 Claude Code 联动配置", #selector(installHooks)))
        }
        for it in hookItems {
            if debugOn { it.isEnabled = false }      // 自测实例里这几项是灰的，点不了
            menu.addItem(it)
        }
        menu.addItem(.separator())
        menu.addItem(action("重新加载素材", #selector(reloadAction)))
        menu.addItem(action("选择素材文件夹…", #selector(choosePetsDir)))
        menu.addItem(action("打开素材文件夹", #selector(openPetsDir)))
        menu.addItem(.separator())
        if let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String { menu.addItem(disabled("\(appDisplayName) \(v)")) }
        menu.addItem(action("退出", #selector(quit)))
        menu.autoenablesItems = false
        refreshHookStatus()
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.isEnabled = false
        return it
    }

    private func action(_ title: String, _ sel: Selector) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        it.target = self
        return it
    }

    @objc private func togglePet(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        setPet(id, on: controllers[id] == nil)
    }

    /// 勾选或取消勾选一只宠物，立刻生效并记住。
    /// 取消：它手上的会话（连同等着的批准）按派发规则交给剩下的猫，它播完退场动作渐隐消失；
    /// 一只都不剩时会话先没有猫接，应用留在菜单栏照常收事件，批准继续等（终端里照样能答）。
    /// 勾选：出现在一个空位；已经交出去的会话不要回来，只接之后的新会话（和当时没有猫接的）。
    func setPet(_ id: String, on: Bool) {
        guard let p = pets.first(where: { $0.id == id }), on != (controllers[id] != nil) else { return }
        var h = hidden
        if on {
            h.remove(id)
            hidden = h
            if let old = leaving.removeValue(forKey: id) { old.close() }     // 还在退场就又勾上了
            if let c = show(p) {
                c.place(freeSpot(for: c))
                c.appear()
            }
        } else if let c = controllers.removeValue(forKey: id) {
            h.insert(id)
            hidden = h
            leaving[id] = c
            c.retire { [weak self, weak c] in
                if let s = self, let c = c, s.leaving[id] === c { s.leaving[id] = nil }
            }
        }
        sessions.assign()
        syncAll()
    }

    /// 这只的素材已经不在了（移除、替换）：马上收掉它，手上的会话按派发规则交给别的宠物，帧缓存一起清掉
    func forgetPet(_ id: String) {
        controllers.removeValue(forKey: id)?.close()
        leaving.removeValue(forKey: id)?.close()
        if let p = pets.first(where: { $0.id == id }) { Set(p.sheets.map { $0.cacheDir }).forEach { try? FileManager.default.removeItem(at: $0) } }
        pets.removeAll { $0.id == id }
        thumbs[id] = nil
        hidden.remove(id)
        sessions.assign()
        syncAll()
    }

    /// 上场的空位：先看它上次待的地方，被别的猫占着就沿屏幕底边往左找最近的空处
    private func freeSpot(for c: PetController) -> CGPoint {
        let others = controllers.values.filter { $0 !== c }
        func free(_ x: CGFloat) -> Bool {
            others.allSatisfy { o in
                abs(o.pos.y - c.pos.y) > 60 || abs(o.pos.x - x) >= max(c.approachNeed(o), o.approachNeed(c), 80)
            }
        }
        if free(c.pos.x) { return c.pos }
        let vf = NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(c.pos) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        var best: CGFloat? = nil
        var x = vf.maxX - 120
        while x >= vf.minX + 120 {
            if free(x), best == nil || abs(x - c.pos.x) < abs(best! - c.pos.x) { best = x }
            x -= 20
        }
        return CGPoint(x: best ?? c.pos.x, y: c.pos.y)
    }

    @objc private func setSize(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double else { return }
        defaults.set(v, forKey: "scale")
        for c in controllers.values { c.setScale(CGFloat(v)) }
    }

    @objc private func togglePause() {
        paused.toggle()
        for c in controllers.values { c.paused = paused }
    }

    @objc func toggleBackground() {
        showBackground.toggle()
        syncAll()
        updateStatusDot()
    }

    @objc private func toggleTask() {
        showTask.toggle()
        syncBubbles()
    }

    @objc private func toggleLabels() {
        showLabels.toggle()
        syncBubbles()
    }

    @objc private func toggleBubbles() {
        bubblesOn.toggle()
        if !bubblesOn { interactions.cancelAll() }
        syncBubbles()
    }

    @objc private func resetPositions() {
        for (i, p) in pets.enumerated() {
            defaults.removeObject(forKey: "pos." + p.id)
            controllers[p.id]?.resetPosition(index: i)
        }
    }

    @objc private func reloadAction() { reloadPets() }

    // MARK: 自测

    var debugLeaving: [String] { leaving.keys.sorted() }
    var debugHidden: [String] { hidden.sorted() }
    var debugPetsDir: String { petsDir.path }

    /// 把一个菜单的内容原样列出来
    func debugDump(_ menu: NSMenu) -> [[String: Any]] {
        menu.items.map { it in
            if it.isSeparatorItem { return ["separator": true] }
            var o: [String: Any] = ["title": it.title, "on": it.state == .on, "enabled": it.isEnabled, "indent": it.indentationLevel,
                                    "image": it.image.map { [Double($0.size.width), Double($0.size.height)] } ?? []]
            if let sub = it.submenu { o["submenu"] = debugDump(sub) }
            return o
        }
    }

    @objc private func choosePetsDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = petsDir
        panel.prompt = "用这个文件夹"
        panel.message = "选一个放宠物素材的文件夹（里面每只宠物一个子文件夹）"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            defaults.set(url.path, forKey: "petsDir")
            reloadPets()
        }
    }

    @objc private func openPetsDir() {
        try? FileManager.default.createDirectory(at: petsDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(petsDir)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: 钩子配置（HooksInstaller：先备份、只增不改；不依赖 python3）

    /// 自测实例绝不动真实的 ~/.claude/settings.json：只有把配置文件和脚本目录都指到别处（CATPETS_HOOKS_SETTINGS、
    /// CATPETS_HOOKS_SUPPORT）才允许装卸；查状态是只读的，不受限制。
    private var hookTarget: (settings: String?, support: String?, writable: Bool) {
        let env = ProcessInfo.processInfo.environment
        let a = env["CATPETS_HOOKS_SETTINGS"].flatMap { $0.isEmpty ? nil : $0 }, b = env["CATPETS_HOOKS_SUPPORT"].flatMap { $0.isEmpty ? nil : $0 }
        return (a, b, !debugOn || (a != nil && b != nil))
    }

    func runHookTool(_ args: [String], done: @escaping (Int32, String) -> Void) {
        let t = hookTarget
        guard let cmd = args.first else { done(2, ""); return }
        if cmd != "status", !t.writable { done(-1, "自测模式，不改联动配置"); return }
        DispatchQueue.global().async {
            let (code, out) = HooksInstaller.run(cmd, notifyOnly: args.contains("--notify-only"), settings: t.settings, support: t.support)
            DispatchQueue.main.async { done(code, out.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    func refreshHookStatus() {
        runHookTool(["status"]) { [weak self] code, out in
            if code == 0 { self?.hookStatus = out }
        }
    }

    @objc private func installHooks() { runAndReport("install") }
    @objc private func uninstallHooks() { runAndReport("uninstall") }

    private func runAndReport(_ arg: String) {
        if debugOn { NSLog("CatPets: 自测模式，不弹窗装卸联动配置"); return }
        runHookTool([arg]) { [weak self] code, out in
            self?.refreshHookStatus()
            let a = NSAlert()
            a.messageText = code == 0 ? (arg == "install" ? "联动配置已安装" : "联动配置已移除") : "没成功"
            a.informativeText = out + (code == 0 && arg == "install" ? "\n\n新开的 Claude Code 会话会自动生效。" : "")
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
    }
}
