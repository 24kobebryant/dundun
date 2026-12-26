import AppKit
import CoreImage

/// 自测工具，只在 CATPETS_DEBUG=1 时能用（GET /debug/...）。
/// 这里没有任何能替用户“批准”的入口；decide / reply / stop 只对 session_id 以 "test-" 开头的假会话生效。
final class DebugTools {
    private var backdrop: NSWindow?

    /// CATPETS_DEBUG_BACKDROP="x,y,w,h,style"：一启动就铺好背景板，把猫定格排在里面
    func launch(app: AppDelegate) {
        guard let e = ProcessInfo.processInfo.environment["CATPETS_DEBUG_BACKDROP"] else { return }
        let p = e.split(separator: ",").map(String.init)
        guard p.count == 5, let x = Double(p[0]), let y = Double(p[1]), let w = Double(p[2]), let h = Double(p[3]) else { return }
        let rect = NSRect(x: x, y: y, width: w, height: h)
        setBackdrop(style: p[4], rect: rect, app: app)
        let list = app.controllers.values.sorted { $0.pet.id < $1.pet.id }
        for (i, c) in list.enumerated() {
            c.debugPlace(CGPoint(x: rect.minX + rect.width * CGFloat(i + 1) / CGFloat(list.count + 1), y: rect.minY + 40))
            c.debugPose(clip: "idle", frame: 0, flip: false)
        }
    }

    /// 自测实例里点了会话该去哪里：只记下来，不真的去。away 里的应用当作没开着
    static var gone: [String] = [], away: Set<String> = []
    static func went(_ p: Place) -> Bool {
        if let l = p.link { gone.append(l.absoluteString); return true }
        if p.bundle.isEmpty || away.contains(p.bundle) { return false }
        gone.append(p.bundle)
        return true
    }

    func handle(_ path: String, app: AppDelegate) -> Data? {
        guard let comps = URLComponents(string: path) else { return nil }
        var q: [String: String] = [:]
        for it in comps.queryItems ?? [] { q[it.name] = it.value ?? "" }
        func num(_ k: String) -> CGFloat? { q[k].flatMap { Double($0) }.map { CGFloat($0) } }
        func json(_ o: Any) -> Data? { try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) }
        let targets: [PetController] = {
            if let id = q["pet"], !id.isEmpty { return app.controllers[id].map { [$0] } ?? [] }
            return Array(app.controllers.values)
        }()

        if comps.path.hasPrefix("/debug/addpet/") || comps.path.hasPrefix("/debug/welcome/") || comps.path.hasPrefix("/debug/about/") || comps.path == "/debug/hooks" {
            return app.debugAddPet(comps.path, q)
        }
        if comps.path.hasPrefix("/debug/import/") { return app.debugImport(comps.path, q) }
        switch comps.path {
        case "/debug/pets":
            return json(app.controllers.values.sorted { $0.pet.id < $1.pet.id }.map { $0.debugInfo() })
        case "/debug/snapshot":
            return targets.first?.snapshotPNG()
        case "/debug/render":
            return render(app: app, scale: num("scale") ?? 2, menu: q["menu"] == "1")
        case "/debug/scroll":
            // 把气泡里可滚动的区域（列表、命令区）滚到某个位置：0 = 顶，1 = 底
            targets.forEach { $0.bubble.debugScroll(to: num("to") ?? 0) }
        case "/debug/click":
            // 像真的点一下那样把按下、抬起交给气泡的窗口（不经过系统的鼠标）。on = 点写着什么的那一处；或者 x、y = 离气泡左上角多远；
            // down=1 只按下、up=1 只抬起。批准那一排按钮点不了
            return json(targets.first?.bubble.debugClick(on: q["on"], at: num("x").flatMap { x in num("y").map { CGPoint(x: x, y: $0) } }, down: q["up"] != "1", up: q["down"] != "1", nth: Int(q["nth"] ?? "") ?? 1) ?? [:])
        case "/debug/gone":
            // 点了以后去过哪里（读一次就清空）；away = 当作没开着的应用
            if let a = q["away"] { DebugTools.away = Set(a.split(separator: ",").map(String.init)) }
            defer { DebugTools.gone = [] }
            return json(["gone": DebugTools.gone])
        case "/debug/type":
            // 往回复框里填字（看发送按钮激活的样子）。只是填，不发送
            targets.forEach { $0.bubble.debugType(q["text"] ?? "") }
        case "/debug/backdrop":
            setBackdrop(style: q["style"] ?? "off",
                        rect: NSRect(x: num("x") ?? 0, y: num("y") ?? 0, width: num("w") ?? 800, height: num("h") ?? 500),
                        app: app)
        case "/debug/place":
            if let x = num("x"), let y = num("y") { targets.forEach { $0.debugPlace(CGPoint(x: x, y: y)) } }
        case "/debug/pose":
            targets.forEach { $0.debugPose(clip: q["clip"] ?? "", frame: Int(q["frame"] ?? "") ?? 0, flip: q["flip"] == "1") }
        case "/debug/walk":
            // force：0 = 和平时闲逛一样守规矩（落点被占就少走或不走）；1 = 落点照给的来，途中照常让别的猫（缺省）；2 = 完全不管别的猫
            targets.forEach { $0.debugWalk(dir: q["dir"] == "-1" ? -1 : 1, dist: num("dist") ?? 160, look: q["look"] == "1", force: Int(q["force"] ?? "") ?? 1) }
        case "/debug/drag":
            // 照真的拖动那条路走：phase=begin 抓起、move（带 x、y）挪、end 放下
            let p: CGPoint? = (num("x") != nil && num("y") != nil) ? CGPoint(x: num("x")!, y: num("y")!) : nil
            targets.forEach { $0.debugDrag(phase: q["phase"] ?? "end", to: p) }
        case "/debug/warp":
            if let k = num("k"), k >= 1 { AppDelegate.warp = Int(k) }
        case "/debug/gaps":
            // 走路穿不穿猫的统计：on=1 开始、reset=1 清零
            if q["reset"] == "1" { WalkAudit.reset() }
            if let on = q["on"] { WalkAudit.on = on == "1" }
            return json(WalkAudit.report())
        case "/debug/screen":
            // 屏幕信息全从 AppKit / CoreGraphics 读，不碰会弹授权的接口
            let d = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
            return json(["locked": (d["CGSSessionScreenIsLocked"] as? Bool) ?? false,
                         "onConsole": (d["kCGSSessionOnConsoleKey"] as? Bool) ?? false,
                         "screenCapture": CGPreflightScreenCaptureAccess(),
                         "screens": NSScreen.screens.map { s in
                             ["frame": [Double(s.frame.minX), Double(s.frame.minY), Double(s.frame.width), Double(s.frame.height)],
                              "visible": [Double(s.visibleFrame.minX), Double(s.visibleFrame.minY), Double(s.visibleFrame.width), Double(s.visibleFrame.height)],
                              "scale": Double(s.backingScaleFactor), "main": s == NSScreen.main] as [String: Any] }])
        case "/debug/quiet":
            // 离开循环动作时的衔接：每个循环行，从任何一帧的任何时刻离开，最久等多久、接缝（轮廓和第 0 帧的差异）最大多少
            var out: [[String: Any]] = []
            for c in targets.sorted(by: { $0.pet.id < $1.pet.id }) {
                for clip in c.pet.clips.values.sorted(by: { $0.name < $1.name }) {
                    guard let qd = clip.metrics?.quiet, !qd.isEmpty else { continue }
                    var maxWait = 0.0, maxDiff = 0.0, toZero = 0.0, total = 0.0, sumWait = 0.0, worst: [String: Any] = [:]
                    for f in 0..<clip.count {
                        // 一帧里按 10 毫秒一格扫（离开的时刻可以落在任何地方）
                        var t = 0.0
                        while t < clip.durations[f] {
                            let w = min(0.01, clip.durations[f] - t)
                            let p = clip.quietPlan(frame: f, frameT: t)
                            total += w; sumWait += p.wait * w
                            if p.frame == 0 { toZero += w }
                            if p.wait > maxWait { maxWait = p.wait }
                            if p.diff > maxDiff { maxDiff = p.diff; worst = ["from": f, "to": p.frame, "waitMs": p.wait * 1000] }
                            t += 0.01
                        }
                    }
                    out.append(["pet": c.pet.id, "clip": clip.name, "frames": clip.count, "loopSec": clip.total,
                                "maxWaitMs": (maxWait * 1000).rounded(), "meanWaitMs": (sumWait / max(total, 0.001) * 1000).rounded(),
                                "maxSeamDiff": (maxDiff * 10000).rounded() / 10000, "worst": worst,
                                "shareEndingOnFrame0": (toZero / max(total, 0.001) * 1000).rounded() / 1000,
                                "noWaitMaxJump": ((qd.max() ?? 0) * 10000).rounded() / 10000,
                                "diffs": qd.map { ($0 * 10000).rounded() / 10000 }])
                }
            }
            return json(["settleLog": PetController.settleLog, "rows": out])
        case "/debug/occlude":
            // 假装窗口被挡住（on=1）/ 露出来（on=0）/ 交还给系统判断（不带 on）；返回系统现在怎么看每个窗口
            targets.forEach { $0.debugOccluded = q["on"].map { $0 == "1" } }
            return json(app.controllers.values.map { ["pet": $0.pet.id, "systemVisible": $0.window.occlusionState.contains(.visible), "occluded": $0.occluded] as [String: Any] })
        case "/debug/lean":
            // 自测：v=0/1/2，同内存吃紧 / 屏幕黑着时的少留帧
            if let v = num("v") { PetController.lean = Int(v); app.controllers.values.forEach { $0.trimNow() } }
            return json(["lean": PetController.lean])
        case "/debug/rate":
            // full=1 关掉空闲降拍（和旧版一样每秒 60 拍），full=0 打开
            if let f = q["full"] { AppDelegate.fullRate = f == "1" }
            return json(["fullRate": AppDelegate.fullRate, "idleStep": AppDelegate.idleStep, "lowPower": AppDelegate.lowPower])
        case "/debug/tasktitle":
            // 一句话会被取成什么标题（取不到是 null）
            let t: Any = TaskTitle.from(prompt: q["p"] ?? "") ?? NSNull()
            return json(["title": t])
        case "/debug/words":
            // 取字规则一句一句直接问
            let p = q["p"] ?? "", d = Words.done(p)
            return json(["task": Words.task(prompt: p) ?? NSNull(), "handoff": Words.handoff(prompt: p) ?? NSNull(), "sure": (Words.task(prompt: p) ?? Words.handoff(prompt: p)).map(Words.isSure) ?? false, "result": Words.result(p), "greeting": Words.isGreeting(p), "first": d.first, "points": d.points,
                         "question": Words.question(p), "show": Words.show(p), "sentences": Words.sentences(p)] as [String: Any])
        case "/debug/session":
            guard let s = app.sessions.sessions[q["sid"] ?? ""] else { return nil }
            return json(["title": s.taskTitle, "name": s.sessionName, "project": s.project?.name ?? "", "projectKey": s.project?.key ?? "", "home": s.home, "headReads": s.backgroundReads, "nameOpens": NameBook.opens, "names": [s.names.custom, s.names.running, s.names.desktop, s.names.ai], "place": s.place.link?.absoluteString ?? s.place.bundle, "page": s.place.page?.absoluteString ?? "", "deskIndex": NameReader.queue.sync { NameBook.DeskIndex.last }, "user": s.promptTitle, "handoff": s.handoffTitle, "said": s.shown.said, "doing": s.shown.doing, "step": s.shown.step,
                         "state": s.state.rawValue, "turnSeconds": TaskTitle.clock.timeIntervalSince(s.turnStart), "recovered": s.recovered,
                         "reads": TranscriptTail.reads, "changes": SessionManager.doingChanges, "question": s.question?.text ?? NSNull()] as [String: Any])
        case "/debug/rows":
            return json(targets.map { ["pet": $0.pet.id, "rows": $0.bubble.debugRows, "fromBottom": $0.bubble.debugFromBottom] })
        case "/debug/command":
            return json(targets.first?.bubble.debugCommand ?? [:])
        case "/debug/box":
            return json(targets.map { $0.debugBox })
        case "/debug/sit":
            targets.forEach { $0.debugSit() }
        case "/debug/freeze":
            targets.forEach { $0.debugFrozen = q["on"] != "0" }
        case "/debug/appearance":
            let dark: Bool? = q["mode"] == "dark" ? true : (q["mode"] == "light" ? false : nil)
            // app=1：连这个进程的外观一起换（真菜单跟的是它）。只影响开发版自己这个进程
            if q["app"] == "1" { NSApp.appearance = dark.map { NSAppearance(named: $0 ? .darkAqua : .aqua)! } }
            for c in targets {
                c.forcedDark = dark
                c.bubble.forcedAppearance = dark.map { NSAppearance(named: $0 ? .darkAqua : .aqua)! }
            }
        case "/debug/rim":
            // 轮廓光：on=1|0 开关，r= 晕开的宽度（点），dark= / light= 两种外观下的不透明度。只改这个进程里的数，不存
            if let on = q["on"] { PetController.rimOn = on == "1" }
            if let r = num("r") { PetController.rimRadius = r }
            if let v = num("dark") { PetController.rimOpacityDark = Float(v) }
            if let v = num("light") { PetController.rimOpacityLight = Float(v) }
            app.controllers.values.forEach { $0.applyRim() }
            return json(["on": PetController.rimOn, "r": Double(PetController.rimRadius),
                         "dark": Double(PetController.rimOpacityDark), "light": Double(PetController.rimOpacityLight)])
        case "/debug/menu":
            // 真截屏用：弹出“⋯”的真菜单，几秒后自己收起。屏幕锁着时不弹（弹了也看不见，还可能卡在菜单里）
            let d = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
            if (d["CGSSessionScreenIsLocked"] as? Bool) == true { return json(["ok": false, "why": "locked"]) }
            return json(["ok": targets.map { $0.bubble.debugPopMore(seconds: Double(num("seconds") ?? 3)) }.contains(true)])
        case "/debug/expand":
            for c in targets {
                c.bubble.forcedExpanded = q["on"] == "1" ? true : (q["on"] == "0" ? false : nil)
                c.bubble.forcedHoverRow = (q["row"] ?? "").isEmpty ? nil : q["row"]
                c.bubble.ignoreMouse = q["mouse"] == "0"
                if let o = q["open"] { c.bubble.debugOpen(row: o.isEmpty ? nil : o) }
            }
        case "/debug/hover":
            // 假装鼠标停在这只猫上（挤在一起时它该临时最优先展开）
            // bubble=1：当作鼠标停在气泡上（气泡该一点不动）
            if q["bubble"] != nil { targets.forEach { $0.bubble.forcedHold = q["bubble"] == "1" } }
            else { targets.forEach { $0.bubble.forcedHover = q["on"] == "1" } }
        case "/debug/scale":
            // 临时换显示大小（不存进设置）
            if let v = num("v"), v > 0.1 { targets.forEach { $0.setScale(v) } }
        case "/debug/fades":
            return json(targets.map { ["pet": $0.pet.id, "fades": $0.bubble.debugFades] })
        case "/debug/hit":
            // 屏幕上这个点算不算点在猫身上（dx、dy 相对落地点，单位点）
            return json(targets.map { c in
                ["pet": c.pet.id, "hit": c.hit(screenPoint: CGPoint(x: c.pos.x + (num("dx") ?? 0), y: c.pos.y + (num("dy") ?? 0)))] as [String: Any]
            })
        case "/debug/mouse":
            // 拿 (x, y) 当鼠标位置喂给每一拍的命中和穿透切换（不发系统事件、不动真鼠标）；off=1 还给真鼠标。
            // 开着的时候右键和单击只计数，不弹菜单、不跳终端
            if q["off"] == "1" { PetController.debugMouse = nil; AppDelegate.debugRightClicks = nil }
            else if let x = num("x"), let y = num("y") {
                PetController.debugMouse = CGPoint(x: x, y: y)
                if AppDelegate.debugRightClicks == nil { AppDelegate.debugRightClicks = []; AppDelegate.debugClicks = [] }
            }
            return json(mouseState(app))
        case "/debug/hitmask":
            // 这只猫现在这一帧哪些点算可点：相对落地点、每 step 点一格，返回 [[dx, dy], ...]
            guard let c = targets.first, let box = c.opaqueBox else { return json([]) }
            let st = max(num("step") ?? 2, 1)
            var out: [[Int]] = []
            var dy = (box.minY - c.pos.y - 6).rounded()
            while dy <= box.maxY - c.pos.y + 6 {
                var dx = (box.minX - c.pos.x - 6).rounded()
                while dx <= box.maxX - c.pos.x + 6 {
                    if c.hit(screenPoint: CGPoint(x: c.drawnFeet.x + dx, y: c.drawnFeet.y + dy)) { out.append([Int(dx), Int(dy)]) }
                    dx += st
                }
                dy += st
            }
            return json(out)
        case "/debug/mousestate":
            return json(mouseState(app))
        case "/debug/event":
            // 往“系统会把这个点的事件交给谁”的那个窗口里注入一个鼠标事件（NSWindow.sendEvent，只在本进程里）。
            // 谁收：从上到下第一个不穿透（ignoresMouseEvents == false）且框住这个点的猫窗口；没有就是穿透到别的应用。
            guard let m = PetController.debugMouse, let kind = q["type"] else { return json(["ok": false, "why": "先 /debug/mouse"]) }
            let types: [String: NSEvent.EventType] = ["down": .leftMouseDown, "drag": .leftMouseDragged, "up": .leftMouseUp, "right": .rightMouseDown]
            guard let t = types[kind] else { return json(["ok": false]) }
            let order = NSApp.orderedWindows
            let cats = app.controllers.values.filter { !$0.window.ignoresMouseEvents && $0.window.frame.contains(m) }
                .sorted { (order.firstIndex(of: $0.window) ?? 99) < (order.firstIndex(of: $1.window) ?? 99) }
            // 拖动和松开跟着按下时的那个窗口（系统也是这样）
            let target: PetController? = (kind == "drag" || kind == "up") ? app.controllers.values.first { $0.pet.id == DebugTools.pressedPet } : cats.first
            guard let c = target else { DebugTools.pressedPet = nil; return json(["ok": true, "delivered": "", "state": mouseState(app)]) }
            if kind == "down" { DebugTools.pressedPet = c.pet.id }
            if kind == "up" { DebugTools.pressedPet = nil }
            if let ev = NSEvent.mouseEvent(with: t, location: c.window.convertPoint(fromScreen: m), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: c.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: kind == "up" ? 0 : 1) {
                c.window.sendEvent(ev)
            }
            return json(["ok": true, "delivered": c.pet.id, "state": mouseState(app)])
        case "/debug/play":
            // 照平时的路子播一个动作：后台解码，好了再播（带 enter / exit）
            targets.forEach { $0.debugPlay(q["clip"] ?? "") }
        case "/debug/seek":
            // 把正在播的动作拨到第几帧
            targets.forEach { $0.debugSeek(Int(q["frame"] ?? "") ?? 0) }
        case "/debug/cuts":
            // 每次换动作时上一个动作停在哪一帧；reset=1 开始重新记
            let log = PetController.cutLog ?? []
            if q["reset"] == "1" { PetController.cutLog = [] }
            return json(log)
        case "/debug/clock":
            // 把气泡时长用的钟往后拨（add=秒，累加；set=秒）；返回重写过几次、现在有没有气泡在等下一次变化
            if let v = num("add") { TaskTitle.clockOffset += Double(v) }
            if let v = num("set") { TaskTitle.clockOffset = Double(v) }
            return json(["offset": TaskTitle.clockOffset, "refreshes": AppDelegate.elapsedRefreshes,
                         "pending": targets.compactMap { $0.bubble.elapsedNext.map { $0.timeIntervalSince(TaskTitle.clock) } }])
        case "/debug/focus":
            // 把输入焦点放进回复框（只在自己这个透明实例里），看重排会不会打断打字
            return json(targets.map { $0.bubble.debugFocus(select: q["caret"].flatMap { Int($0) }) })
        case "/debug/mem":
            // 进程占的内存（phys_footprint，和“活动监视器”里的内存一栏同一个数）、每只猫现在解码着多少帧、缓存转换记录
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            var ru = rusage()
            getrusage(RUSAGE_SELF, &ru)
            let cpu = Double(ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) + Double(ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1e6
            var decoded: [String: Any] = [:]
            for c in app.controllers.values {
                decoded[c.pet.id] = ["frames": c.decodedNow.frames, "mb": Double(c.decodedNow.bytes) / 1048576,
                                     "cached": c.pet.sheets.filter { $0.loaded }.count, "sheets": c.pet.sheets.count] as [String: Any]
            }
            return json(["footprintMB": kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1048576 : -1,
                         "cpuSeconds": cpu, "decoded": decoded, "builds": q["builds"] == "1" ? FrameCache.log : [],
                         "decodeCount": FrameStore.decodeCount,
                         "decodeMsAvg": FrameStore.decodeCount > 0 ? FrameStore.decodeMsSum / Double(FrameStore.decodeCount) : 0,
                         "decodeMsMax": FrameStore.decodeMsMax])
        case "/debug/perf":
            // 播放有没有掉帧：定时器每一拍的间隔、相邻两帧实际间隔和素材标的差多少、该换帧时位图没备好的次数、
            // “做完了 / 出错了”从状态到达到第一帧上屏的时间。reset=1 清零重新计
            func stats(_ a: [Double]) -> [String: Any] {
                guard !a.isEmpty else { return ["n": 0] }
                let s = a.sorted()
                func pct(_ p: Double) -> Double { s[min(s.count - 1, Int(Double(s.count) * p))] }
                return ["n": s.count, "mean": s.reduce(0, +) / Double(s.count), "p50": pct(0.5), "p95": pct(0.95), "p99": pct(0.99),
                        "min": s[0], "max": s[s.count - 1]]
            }
            let out: [String: Any] = ["tickGapMs": stats(AppDelegate.tickGaps), "tickWorkMs": stats(AppDelegate.tickWork),
                                      "frameErrMs": stats(PetController.frameErrs),
                                      "frameErrAbsMs": stats(PetController.frameErrs.map { abs($0) }),
                                      "lateOver20ms": PetController.frameErrs.filter { $0 > 20 }.count,
                                      "framesShown": PetController.framesShown, "missTicks": PetController.missTicks,
                                      "stateLatency": PetController.stateLatency, "missLog": PetController.missLog]
            if q["reset"] == "1" {
                AppDelegate.tickGaps = []; AppDelegate.tickWork = []
                PetController.frameErrs = []; PetController.framesShown = 0; PetController.missTicks = 0
                PetController.stateLatency = []; PetController.missLog = []
                FrameStore.decodeCount = 0; FrameStore.decodeMsSum = 0; FrameStore.decodeMsMax = 0
            }
            return json(out)
        case "/debug/tempo":
            // 把“隔多久做一个闲时动作”调快 k 倍（只影响计时，不影响动作本身）
            if let k = num("k"), k > 0 { PetController.tempo = Double(k) }
        case "/debug/measure":
            return json(measure(app: app))
        case "/debug/contrast":
            // 各种字对实际背景的对比度。glass = 毛玻璃透出来的颜色（0…1 的灰度），不给就按最坏情况：
            // 深色外观后面是纯白，浅色外观后面是纯黑。
            var out: [String: Any] = [:]
            for dark in [true, false] {
                let v = num("glass") ?? (dark ? 1 : 0)
                out[dark ? "dark" : "light"] = BubblePalette(dark: dark).contrastReport(glass: (v, v, v))
            }
            return json(out)
        case "/debug/mute":
            // 自测：等于在某一行上点右键选“不显示这个会话”（on=0 恢复这一个；all=0 等于菜单里的“恢复显示”）；rowmenu=1 只看那一行的右键菜单有什么
            if q["all"] == "0" { app.sessions.sessions.values.forEach { $0.muted = false }; app.syncAll(); return json(["ok": true]) }
            if let v = q["content"] { app.showTask = v == "1"; app.syncAll(); return json(["ok": true]) }
            if q["bg"] != nil { app.toggleBackground(); return json(["ok": true]) }
            if let pet = q["catmenu"], let c = app.controllers[pet] { return json(["items": app.debugDump(app.catMenu(c))]) }
            guard let sid = q["sid"], app.sessions.sessions[sid] != nil else { return json(["ok": false]) }
            if q["rowmenu"] == "1" { return json(["items": app.rowMenu(sid: sid)?.items.map { $0.title } ?? []]) }
            app.setMuted(sid: sid, q["on"] != "0")
        case "/debug/assign":
            // 把一个假会话指给某只猫（正常是派给手上最少的猫，自测时要能摆出固定的局面）
            guard let sid = q["sid"], sid.hasPrefix("test-"), let s = app.sessions.sessions[sid],
                  let pet = q["pet"], app.controllers[pet] != nil else { return json(["ok": false]) }
            s.petID = pet
            app.syncAll()
        case "/debug/stage":
            // 真截屏用：应用一直全透明运行，只在截图那一两秒让“落在给定矩形里的猫、它们的气泡、背景板”显形。
            // on=0 全部重新隐身。矩形外的猫始终看不见。
            let on = q["on"] == "1"
            let r = NSRect(x: num("x") ?? 0, y: num("y") ?? 0, width: num("w") ?? 0, height: num("h") ?? 0)
            for c in app.controllers.values { c.stageShown = on && r.contains(c.pos) }
            backdrop?.alphaValue = (on || !PetController.hiddenForTest) ? 1 : 0
        case "/debug/setpet":
            // 和在“宠物”子菜单里点一下走的是同一个函数
            guard let id = q["id"] else { return json(["ok": false]) }
            app.setPet(id, on: q["on"] == "1")
        case "/debug/reload":
            app.reloadPets()
        case "/debug/app":
            let main = NSMenu(); app.fillMenu(main)
            var o: [String: Any] = ["onDesktop": app.controllers.keys.sorted(), "leaving": app.debugLeaving, "closed": app.debugHidden,
                                    "all": app.pets.map { ["id": $0.id, "name": $0.displayName] }, "petsDir": app.debugPetsDir,
                                    "dot": app.statusDotKind ?? "", "pokes": app.pokes,
                                    "attention": app.orphanAttention.map { $0.id },
                                    "sessions": app.sessions.sessions.values.sorted { $0.id < $1.id }.map { ["sid": $0.id, "pet": $0.petID ?? "", "state": $0.state.rawValue] },
                                    "menu": app.debugDump(main)]
            if let id = q["pet"], let c = app.controllers[id] { o["catMenu"] = app.debugDump(app.catMenu(c)) }
            return json(o)
        case "/debug/menushot":
            // 把爪印菜单（和展开的“宠物”子菜单）按现在的内容画成一张图；不弹真菜单，不上屏
            return MenuShot.png(app: app, dark: q["mode"] == "dark")
        case "/debug/house":
            // later=<秒>：假装已经过了这么久
            app.sessions.housekeeping(now: Date().addingTimeInterval(Double(q["later"] ?? "") ?? 0))
        case "/debug/away":
            app.sessions.away = q["on"] == "1"
        case "/debug/linger":
            if let v = num("done") { SessionManager.doneLinger = TimeInterval(v) }
        case "/debug/decide":
            guard let sid = q["sid"], sid.hasPrefix("test-"),
                  let p = app.interactions.firstPermission(for: sid) else { return json(["ok": false]) }
            let d: BubbleDecision
            switch q["decision"] {
            case "allow": d = .allow
            case "stop": d = .denyStop
            default: d = .deny
            }
            return json(["ok": app.interactions.decide(id: p.id, d)])
        case "/debug/reply":
            // 照点按钮那条路走一遍：往这只猫气泡的回复框里填字再点按钮。只认 test- 假会话；
            // 自测实例的剪贴板是它自己的一块，也不会真的切到终端
            guard let c = app.controllers[q["pet"] ?? ""], let sid = c.bubble.debugReplySid, sid.hasPrefix("test-") else { return json(["ok": false]) }
            c.bubble.debugType(q["text"] ?? "")
            c.bubble.debugSend()
            return json(["ok": true, "sid": sid, "clipboard": app.replyPasteboard.string(forType: .string) ?? "",
                         "left": c.bubble.debugReplyState.field, "button": c.bubble.debugReplyState.button, "hint": c.bubble.debugReplyState.hint])
        case "/debug/stop":
            guard let sid = q["sid"], sid.hasPrefix("test-") else { return json(["ok": false]) }
            app.interactions.requestStop(sid: sid)
        default:
            return nil
        }
        return json(["ok": true])
    }

    static var pressedPet: String?

    private func mouseState(_ app: AppDelegate) -> [String: Any] {
        let m = PetController.mouseNow
        return ["mouse": [Double(m.x), Double(m.y)], "fake": PetController.debugMouse != nil,
                "rightClicks": AppDelegate.debugRightClicks ?? [], "clicks": AppDelegate.debugClicks,
                "pets": app.controllers.values.sorted { $0.pet.id < $1.pet.id }.map { c in
                    ["pet": c.pet.id, "hit": c.hit(screenPoint: m), "ignoresMouseEvents": c.window.ignoresMouseEvents,
                     "dragging": c.dragging, "x": Double(c.pos.x), "y": Double(c.pos.y),
                     "frame": [Double(c.window.frame.minX), Double(c.window.frame.minY), Double(c.window.frame.width), Double(c.window.frame.height)]] as [String: Any] }]
    }

    /// 屏幕锁着、截不了屏的时候用：应用自己把背景板、猫、气泡合成一张图。
    /// 毛玻璃和窗口阴影是系统画的，这里拿不到，用“把底下的画面模糊后盖一层底色”近似，所以这种图只能看布局和内容，
    /// 质感以真实截屏为准。
    private func render(app: AppDelegate, scale: CGFloat, menu: Bool = false) -> Data? {
        renderRep(app: app, scale: scale, menu: menu)?.representation(using: .png, properties: [:])
    }

    /// “⋯”点开后的菜单是系统画的，合成图里拿不到，这里照着系统菜单的样子画一个示意：
    /// 条目和分隔线取自 Bubble.moreMenuTitles（和真菜单同一份），位置是真菜单弹出的位置。
    private func drawMenuMock(_ titles: [String?], anchor b: NSRect, dark: Bool, in area: NSRect) {
        let font = NSFont.menuFont(ofSize: 13)
        let textW = titles.compactMap { $0 }.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 60
        let w = ceil(textW) + 14 * 2 + 10, rowH: CGFloat = 22, sepH: CGFloat = 11, pad: CGFloat = 5
        let h = titles.reduce(pad * 2) { $0 + ($1 == nil ? sepH : rowH) }
        let r = NSRect(x: b.minX - area.minX, y: b.minY - 4 - h - area.minY, width: w, height: h)
        let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.3)
        sh.shadowBlurRadius = 12
        sh.shadowOffset = NSSize(width: 0, height: -4)
        sh.set()
        (dark ? NSColor(calibratedWhite: 0.17, alpha: 1) : NSColor(calibratedWhite: 0.96, alpha: 1)).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        (dark ? NSColor(white: 1, alpha: 0.2) : NSColor(white: 0, alpha: 0.15)).setStroke()
        path.lineWidth = 0.5
        path.stroke()
        var y = r.maxY - pad
        for t in titles {
            if let t = t {
                y -= rowH
                let a = NSAttributedString(string: t, attributes: [.font: font, .foregroundColor: dark ? NSColor(white: 1, alpha: 0.9) : NSColor(white: 0, alpha: 0.88)])
                a.draw(at: NSPoint(x: r.minX + 14, y: y + (rowH - a.size().height) / 2))
            } else {
                y -= sepH
                (dark ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.12)).setFill()
                NSRect(x: r.minX + 12, y: y + sepH / 2 - 0.5, width: r.width - 24, height: 1).fill()
            }
        }
    }

    /// 在合成图上量每一段字对它实际背景的对比度（WCAG）。
    /// 字的颜色取这一块里最“字”的那部分像素（笔画中心），背景取这一块里占多数的像素。
    private func measure(app: AppDelegate) -> [[String: Any]] {
        let scale: CGFloat = 2
        guard let bd = backdrop, let rep = renderRep(app: app, scale: scale), let data = rep.bitmapData else { return [] }
        let area = bd.frame
        let W = rep.pixelsWide, H = rep.pixelsHigh, bpr = rep.bytesPerRow, spp = rep.samplesPerPixel
        var out: [[String: Any]] = []
        for c in app.controllers.values.sorted(by: { $0.pet.id < $1.pet.id }) {
            for t in c.bubble.debugTextRects() {
                let r = t.rect.offsetBy(dx: -area.minX, dy: -area.minY)
                let x0 = max(0, Int(r.minX * scale)), x1 = min(W, Int(r.maxX * scale))
                let y0 = max(0, H - Int(r.maxY * scale)), y1 = min(H, H - Int(r.minY * scale))
                var lum: [CGFloat] = []
                if x1 > x0, y1 > y0 {
                    for y in y0..<y1 {
                        for x in x0..<x1 {
                            let p = data + y * bpr + x * spp
                            lum.append(BubblePalette.luminance((CGFloat(p[0]) / 255, CGFloat(p[1]) / 255, CGFloat(p[2]) / 255)))
                        }
                    }
                }
                guard lum.count > 50 else { continue }
                lum.sort()
                let mid = lum[lum.count / 2]
                // 字比背景亮还是暗：看两头哪边离中间更远
                let hi = lum[min(lum.count - 1, Int(Double(lum.count) * 0.997))], lo = lum[Int(Double(lum.count) * 0.003)]
                let lightText = (hi - mid) > (mid - lo)
                let fg = lightText ? hi : lo
                let bg = lightText ? lum[Int(Double(lum.count) * 0.30)] : lum[Int(Double(lum.count) * 0.70)]
                let ratio = (max(fg, bg) + 0.05) / (min(fg, bg) + 0.05)
                out.append(["pet": c.pet.id, "kind": t.kind, "text": t.text,
                            "ratio": Double((ratio * 100).rounded() / 100),
                            "fg": Double((fg * 1000).rounded() / 1000), "bg": Double((bg * 1000).rounded() / 1000)])
            }
        }
        return out
    }

    private func renderRep(app: AppDelegate, scale: CGFloat, menu: Bool = false) -> NSBitmapImageRep? {
        guard let bd = backdrop, let bv = bd.contentView else { return nil }
        let area = bd.frame
        let W = Int(area.width * scale), H = Int(area.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = area.size
        guard let gc = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        func drawView(_ v: NSView, at o: CGPoint, alpha: CGFloat = 1) {
            guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: r)
            r.draw(in: NSRect(origin: o, size: v.bounds.size), from: .zero, operation: .sourceOver,
                   fraction: alpha, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        drawView(bv, at: .zero)
        for c in app.controllers.values.sorted(by: { $0.pet.id < $1.pet.id }) where c.isVisibleOnScreen {
            let f = c.window.frame
            drawView(c.debugView, at: CGPoint(x: f.minX - area.minX, y: f.minY - area.minY))
        }
        let ci = CIContext()
        for c in app.controllers.values.sorted(by: { $0.bubble.rank < $1.bubble.rank }) {
            guard let b = c.bubble.debugParts else { continue }
            let o = CGPoint(x: b.frame.minX - area.minX, y: b.frame.minY - area.minY)
            let path = b.path.copy() as! NSBezierPath
            path.transform(using: AffineTransform(translationByX: o.x, byY: o.y))
            let tint = b.dark ? NSColor(calibratedWhite: 0.17, alpha: 1) : NSColor(calibratedWhite: 0.93, alpha: 1)
            gc.flushGraphics()
            var blurred: CGImage?
            if let under = gc.cgContext.makeImage() {
                let img = CIImage(cgImage: under).clampedToExtent()
                    .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 28 * scale])
                    .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6])
                blurred = ci.createCGImage(img, from: CGRect(x: 0, y: 0, width: W, height: H))
            }
            NSGraphicsContext.current = gc
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow()
            sh.shadowColor = NSColor.black.withAlphaComponent(0.28 * b.alpha)
            sh.shadowBlurRadius = 14
            sh.shadowOffset = NSSize(width: 0, height: -5)
            sh.set()
            tint.withAlphaComponent(b.alpha).setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            if let bl = blurred { gc.cgContext.draw(bl, in: CGRect(origin: .zero, size: area.size)) }
            tint.withAlphaComponent((b.dark ? 0.82 : 0.74) * b.alpha).setFill()
            NSRect(origin: .zero, size: area.size).fill()
            NSGraphicsContext.restoreGraphicsState()
            c.bubble.debugContent()?.draw(in: NSRect(origin: o, size: b.frame.size), from: .zero, operation: .sourceOver,
                                          fraction: b.alpha, respectFlipped: false, hints: nil)
        }
        if menu {
            for c in app.controllers.values {
                if let b = c.bubble.debugMoreButton, let parts = c.bubble.debugParts {
                    drawMenuMock(c.bubble.moreMenuTitles, anchor: b, dark: parts.dark, in: area)
                }
            }
        }
        gc.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// 一块自己的背景板：截图只截它的范围，里面不会有别的窗口。猫和气泡提到它上面。
    private func setBackdrop(style: String, rect: NSRect, app: AppDelegate) {
        backdrop?.orderOut(nil)
        backdrop = nil
        let base = NSWindow.Level.floating.rawValue
        guard style != "off" else {
            for c in app.controllers.values {
                c.window.level = .floating
                c.bubble.debugLevel = .floating
            }
            return
        }
        let w = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.level = NSWindow.Level(base + 1)
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let v = BackdropView(frame: NSRect(origin: .zero, size: rect.size))
        v.style = style
        w.contentView = v
        if PetController.hiddenForTest { w.alphaValue = 0 }
        w.orderFrontRegardless()
        backdrop = w
        for c in app.controllers.values {
            c.window.level = NSWindow.Level(base + 2)
            c.bubble.debugLevel = NSWindow.Level(base + 3)
        }
    }
}

/// light / dark：浅灰、深灰；white / black：纯白、纯黑；busy：一屏假的代码编辑器，看气泡在杂乱背景上清不清楚
private final class BackdropView: NSView {
    var style = "light"
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        switch style {
        case "dark": NSColor(calibratedWhite: 0.13, alpha: 1).setFill(); bounds.fill()
        case "white": NSColor.white.setFill(); bounds.fill()
        case "black": NSColor.black.setFill(); bounds.fill()
        case "busy": drawBusy()
        case "busy-dark": drawBusy(dark: true)
        default: NSColor(calibratedWhite: 0.93, alpha: 1).setFill(); bounds.fill()
        }
    }

    private func drawBusy(dark: Bool = false) {
        (dark ? NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.15, alpha: 1) : NSColor.white).setFill()
        bounds.fill()
        // 侧栏
        (dark ? NSColor(calibratedWhite: 0.17, alpha: 1) : NSColor(calibratedRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)).setFill()
        NSRect(x: 0, y: 0, width: 150, height: bounds.height).fill()
        let palette: [NSColor] = [
            NSColor(calibratedRed: 0.80, green: 0.20, blue: 0.45, alpha: 1),
            NSColor(calibratedRed: 0.15, green: 0.45, blue: 0.85, alpha: 1),
            NSColor(calibratedRed: 0.20, green: 0.60, blue: 0.35, alpha: 1),
            NSColor(calibratedRed: 0.85, green: 0.55, blue: 0.10, alpha: 1),
            dark ? NSColor(calibratedWhite: 0.80, alpha: 1) : NSColor(calibratedWhite: 0.20, alpha: 1),
            dark ? NSColor(calibratedWhite: 0.55, alpha: 1) : NSColor(calibratedWhite: 0.55, alpha: 1),
        ]
        var seed: UInt64 = 42
        func rnd() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) % 1000) / 1000
        }
        var y: CGFloat = 12
        while y < bounds.height {
            palette[5].withAlphaComponent(0.6).setFill()
            NSRect(x: 14 + (rnd() < 0.5 ? 12 : 0), y: y + 3, width: 50 + rnd() * 70, height: 7).fill()
            var x: CGFloat = 170 + floor(rnd() * 4) * 22
            let n = Int(rnd() * 7)
            for _ in 0..<n {
                let w = 18 + rnd() * 90
                palette[Int(rnd() * 5.99)].setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: y + 2, width: w, height: 9), xRadius: 2, yRadius: 2).fill()
                x += w + 8
                if x > bounds.width - 60 { break }
            }
            y += 19
        }
        // 一块选中的高亮和一张“图片”
        NSColor(calibratedRed: 0.2, green: 0.5, blue: 1, alpha: 0.18).setFill()
        NSRect(x: 150, y: bounds.height * 0.35, width: bounds.width - 150, height: 19).fill()
        NSGradient(colors: [NSColor.systemPink, NSColor.systemOrange, NSColor.systemYellow])?
            .draw(in: NSRect(x: bounds.width * 0.55, y: bounds.height * 0.12, width: 170, height: 110), angle: 35)
    }
}

/// 自测：走路穿不穿猫。每一步（调快时间时是每个 1/60 秒的小步）量任意两只猫不透明部分外框的间距。
/// 用户拖着、刚摆过位置造成的重叠不算（规则本来就不挪它们），从它们分开那一刻起重新算。
enum WalkAudit {
    static var on = false
    private static var steps = 0
    private static var minGap: [String: Double] = [:]         // 各对猫之间最小的横向间距（外框，点）
    private static var minGapWalking: [String: Double] = [:]  // 其中至少一只在走路时
    private static var overlapSteps: [String: Int] = [:]
    private static var overlapWalking: [String: Int] = [:]
    private static var overlapEvents = 0
    private static var overlapAdvancing = 0                   // 其中：有一只正朝着对方往前走（这才是“走进别的猫”）
    private static var maxDepth = 0.0                         // 重叠最深多少点
    private static var maxDepthAdvancing = 0.0
    private static var depthByCause: [String: Double] = [:]
    private static var stepsByCause: [String: Int] = [:]
    private static var eventsByCause: [String: Int] = [:]
    private static var advByCause: [String: Int] = [:]
    private static var crossings = 0
    private static var excusedSteps = 0
    private static var excused: [String: Bool] = [:]
    private static var inOverlap: [String: Bool] = [:]
    private static var lastOrder: [String: Int] = [:]
    private static var samples: [[String: Any]] = []

    static func reset() {
        steps = 0; minGap = [:]; minGapWalking = [:]; overlapSteps = [:]; overlapWalking = [:]; overlapEvents = 0; overlapAdvancing = 0; maxDepth = 0; maxDepthAdvancing = 0
        depthByCause = [:]; stepsByCause = [:]; eventsByCause = [:]; advByCause = [:]
        crossings = 0; excusedSteps = 0; excused = [:]; inOverlap = [:]; lastOrder = [:]; samples = []
        PetController.counters = [:]
        PetController.walkLog = []
        PetController.maxWalking = 0
        clock0 = PetController.simClock
    }
    private static var clock0 = 0.0

    static func step(_ all: [PetController]) {
        steps += 1
        let list = all.filter { $0.isVisibleOnScreen }.sorted { $0.pet.id < $1.pet.id }
        PetController.maxWalking = max(PetController.maxWalking, list.filter { $0.walkActive }.count)
        var moved: [String: Bool] = [:]
        for c in list { moved[c.pet.id] = c.takeUserMoved() }
        for i in 0..<list.count {
            for j in (i + 1)..<list.count {
                let a = list[i], b = list[j]
                guard let ra = a.opaqueBox, let rb = b.opaqueBox else { continue }
                let key = a.pet.id + "|" + b.pet.id
                let gapX = Double(max(ra.minX - rb.maxX, rb.minX - ra.maxX)), gapY = Double(max(ra.minY - rb.maxY, rb.minY - ra.maxY))
                let overlap = gapX < 0 && gapY < 0
                let order = a.pos.x < b.pos.x ? -1 : (a.pos.x > b.pos.x ? 1 : 0)
                let walking = a.walkActive || b.walkActive
                let byUser = a.dragging || b.dragging || moved[a.pet.id] == true || moved[b.pet.id] == true
                defer { lastOrder[key] = order }
                if byUser {
                    excused[key] = overlap
                    inOverlap[key] = false
                    continue
                }
                if let lo = lastOrder[key], lo != 0, order != 0, lo != order, gapY < 0 {
                    crossings += 1
                    note("crossing", a, b, gapX)
                }
                if excused[key] == true {
                    if overlap { excusedSteps += 1; continue }
                    excused[key] = false
                }
                guard gapY < 0 else { inOverlap[key] = false; continue }
                minGap[key] = min(minGap[key] ?? .greatestFiniteMagnitude, gapX)
                if walking { minGapWalking[key] = min(minGapWalking[key] ?? .greatestFiniteMagnitude, gapX) }
                if overlap {
                    overlapSteps[key, default: 0] += 1
                    if walking { overlapWalking[key, default: 0] += 1 }
                    // 有没有哪只正朝着对方往前走
                    func toward(_ c: PetController, _ o: PetController) -> Bool {
                        guard let adv = c.debugInfo()["advancing"] as? Double, adv != 0 else { return false }
                        return (Double(o.pos.x - c.pos.x)) * adv > 0
                    }
                    let adv = toward(a, b) || toward(b, a)
                    maxDepth = max(maxDepth, -gapX)
                    if adv { maxDepthAdvancing = max(maxDepthAdvancing, -gapX); overlapAdvancing += 1 }
                    // 归因：两个落地点比“猫自己走过去会停下的最近距离”还近 → 只可能是被人（或测试脚本）摆的；
                    // 否则，有一只正在原地做大动作（打滚、伸懒腰、跳、趴下）→ 另一只在它旁边转身或起步；再否则是两只同时转身
                    let dx = abs(a.pos.x - b.pos.x)
                    let cause = dx < min(a.approachNeed(b), b.approachNeed(a)) - 0.5 ? "placedTooClose"
                        : ((a.inWideAction || b.inWideAction) ? "besideWideAction" : "bothTurning")
                    depthByCause[cause] = max(depthByCause[cause] ?? 0, -gapX)
                    stepsByCause[cause, default: 0] += 1
                    if adv { advByCause[cause, default: 0] += 1 }
                    if inOverlap[key] != true {
                        overlapEvents += 1
                        eventsByCause[cause, default: 0] += 1
                        note((adv ? "overlap-advancing/" : "overlap/") + cause, a, b, gapX)
                    }
                }
                inOverlap[key] = overlap
            }
        }
    }

    private static func note(_ what: String, _ a: PetController, _ b: PetController, _ gap: Double) {
        guard samples.count < 200 else { return }
        func d(_ c: PetController) -> [String: Any] {
            let i = c.debugInfo()
            return ["pet": c.pet.id, "x": Double(c.pos.x), "clip": i["clip"] ?? "", "frame": i["frame"] ?? 0, "activity": c.debugActivity,
                    "walkActive": c.walkActive, "exiting": i["exiting"] ?? false]
        }
        samples.append(["what": what, "step": steps, "gap": gap, "a": d(a), "b": d(b)])
    }

    static func report() -> [String: Any] {
        ["on": on, "steps": steps, "simSeconds": Double(steps) / 60, "minGap": minGap, "minGapWalking": minGapWalking,
         "overlapSteps": overlapSteps, "overlapStepsWalking": overlapWalking, "overlapEvents": overlapEvents,
         "overlapStepsAdvancing": overlapAdvancing, "byCause": ["events": eventsByCause, "steps": stepsByCause, "maxDepth": depthByCause, "advancingSteps": advByCause], "maxOverlapDepth": maxDepth, "maxOverlapDepthAdvancing": maxDepthAdvancing,
         "crossings": crossings, "excusedSteps": excusedSteps, "counters": PetController.counters, "samples": samples,
         "maxWalking": PetController.maxWalking,
         "walkStarts": Dictionary(grouping: PetController.walkLog, by: { $0.0 }).mapValues { $0.map { ($0.1 - clock0).rounded() } }]
    }
}
