import AppKit

final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// 系统默认会把已经上屏的窗口整个压到菜单栏以下。猫的窗口比猫大得多（要容得下所有动作），
    /// 窗口被压下来画面就跟着下移，而落地点、命中判定、气泡都还按原来的位置算：猫点不中，气泡指空。
    /// 位置完全由 PetController 自己限制，这里原样放行。
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class PetView: NSView {
    weak var controller: PetController?
    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { controller?.mouseDown() }
    override func mouseDragged(with event: NSEvent) { controller?.mouseDragged() }
    override func mouseUp(with event: NSEvent) { controller?.mouseUp() }
    override func rightMouseDown(with event: NSEvent) { controller?.rightMouseDown(event) }
}

/// 一只猫：一个透明小窗口 + 动画播放 + 自己的行为
final class PetController {

    let pet: Pet
    private(set) var scale: CGFloat
    let window: PetPanel
    private let view: PetView
    private let box = CALayer()               // 一格那么大的容器：落地点对齐、翻转、呼吸都作用在它上面
    private let sprite = CALayer()            // 这一帧裁掉透明边之后的位图，摆在容器里它原来的位置
    private let shadow = CAGradientLayer()
    private var shadowW: CGFloat = 0
    private var shadowX: CGFloat = 0
    private var shadowLift: CGFloat = 0
    private var frozen = false                // 自测：定格在某一帧
    private weak var shownClip: Clip?         // sprite 上现在是哪个动作的哪一帧
    private var shownFrame = -1
    private var shownFlip = false
    private var shownDecoded: DecodedFrame?   // 屏幕上这一帧的位图和透明度表（留着它，鼠标命中才和画面一致）
    private var shownAt: CFTimeInterval = 0
    private var contiguous = false            // 上一帧到这一帧是连着播下来的（不是刚开始一段新的）
    static var hiddenForTest = false          // 自测：窗口全透明，不出现在屏幕上
    /// 自测时把“隔多久做一个动作”调快
    static var tempo: Double = 1
    var neighbors: (() -> [PetController])?   // 桌面上别的猫（走路挑落点时避开）
    var forcedDark: Bool?                     // 自测：按深色或浅色画阴影

    /// 落地点在屏幕上的位置
    private(set) var pos: CGPoint = .zero
    var paused = false
    var onClick: ((PetController) -> Void)?
    var onMoved: ((PetController) -> Void)?
    var onRightClick: ((PetController, NSEvent) -> Void)?
    let bubble = Bubble()
    var menuView: NSView { view }

    // 会话
    private(set) var session: Session?
    private var shownState: SessionState?

    // 播放
    private var clip: Clip?
    private var frame = 0
    private var frameT: Double = 0
    private var looping = true
    private var holdLast = false
    private var onFinish: (() -> Void)?
    private var flip = false
    private var backward = false              // 倒着播（exit: "reverse"）
    // 衔接动作
    private var exiting = false               // 正在播离开上一个动作的那一段
    private var afterExit: (() -> Void)?      // 播完接着做什么；播的过程中又来了新的，只留最新的
    private var walkEnding = false            // 走到了：把这一个循环走完，再接转身坐下

    // 行为
    private enum Activity { case sit, walk, clip }
    private var activity: Activity = .sit
    private var sitLeft: Double = 6
    private var walkTarget: CGFloat = 0
    private var walkDir: CGFloat = 1
    private var blinkIn: Double = 4
    private var blinkSeq: [Int] = []
    private var blinkT: Double = 0
    private var breathPhase: Double = 0
    // 省电：没有变化就不提交图层改动。呼吸每秒只更新约 10 次（幅度 1%、周期 4 秒，一步不到 0.3 点，看不出台阶）；
    // 以前每一拍（60 次每秒）都改一次变换和阴影颜色，窗口服务器跟着每拍重新合成，轮廓光也跟着重新模糊。
    static var breathStep: Double = 0.1
    /// 少留解好的帧：0 平时；1 系统内存吃紧（不预备“做完了 / 出错了”的开头帧，状态来了现解，晚几十毫秒）；
    /// 2 屏幕锁了或黑着（只留当前这一帧）。
    static var lean = 0
    /// 按现在的 lean 立刻放一遍帧（主循环停着的时候用）
    func trimNow() { pumpKey = []; pump() }
    /// 让主循环马上走一拍（它可能正按“下一件事到点再响”在等）
    static var kick: (() -> Void)?
    private var breathAt: Double = 0
    private var appliedBreath: CGFloat = -1
    private var appliedFlip = false
    private var shadowAppliedA: CGFloat = -1
    private var shadowBusy = false
    private var shadowAt: Double = 0
    private var headBusy = false
    /// 离下一次“非走不可”的那一拍还有多久（秒）；0 = 每一拍都要（走路、拖动、渐显渐隐、阴影和气泡还在挪）。
    /// 主循环按所有猫里最近的那个来醒：播动作时只在该换帧的那一拍干活，坐着不动时每秒约 10 拍（呼吸、眨眼倒计时）。
    var nextDue: Double {
        if dragging || pressed || activity == .walk || appearT >= 0 || retiring || settleTo != nil { return 0 }
        if bubble.animating { return 0 }
        // 只剩脚下阴影、气泡跟头的位置在慢慢到位（每次挪不到 1 点）：每秒 30 拍
        let cap: Double = (shadowBusy || headBusy) ? 1.0 / 30 : 0.1
        if frozen { return cap }
        if activity == .sit, !looping { return blinkSeq.isEmpty ? cap : 0 }
        guard let c = clip, frame < c.count else { return cap }
        return min(cap, max(0, c.durations[frame] - frameT))
    }
    /// 走路和拖动：位置每拍都在变，低电量模式下也不降拍
    var needsFullRate: Bool { dragging || activity == .walk }
    /// 窗口被别的窗口完全挡住（或在看不见的桌面上）：不画（逻辑照走，露出来时下一拍就是该有的画面）。
    /// 偏好 occlusionPause 打开才生效；自测用 debugOccluded 强制。
    static var occlusionPause = false
    var debugOccluded: Bool?
    var occluded: Bool {
        if let d = debugOccluded { return d }
        return PetController.occlusionPause && !PetController.hiddenForTest && !window.occlusionState.contains(.visible)
    }
    private var shadowAppliedFrame = CGRect.null
    /// 系统是不是深色外观、开没开“减少动态效果”：每半秒问一次系统（AppDelegate.tick 里刷新），不在每只猫每一拍里问
    static var sysDark = false
    static var reduceMotion = false
    private static var envAt: Double = -10
    static func refreshEnv(now: Double) {
        guard now - envAt >= 0.5 else { return }
        envAt = now
        sysDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    // 状态动作不首尾相接地循环：进入状态播一次，之后安静坐着，隔一阵再播一次
    private var replayName: String?
    private var replayRange: ClosedRange<Double> = 25...70
    private var replayIn: Double = 0

    // 拖动
    private(set) var dragging = false
    private(set) var pressed = false         // 按下到松手之间：窗口锁定为不穿透
    private var dragStartMouse: CGPoint = .zero
    private var dragStartPos: CGPoint = .zero
    private var lastDragX: CGFloat = 0

    /// 自测：拿这个点当鼠标位置（命中、穿透切换、拖动都用它），不读真鼠标
    static var debugMouse: CGPoint?
    static var mouseNow: CGPoint { debugMouse ?? NSEvent.mouseLocation }
    /// 窗口实际位置和落地点对不上的次数（应该一直是 0）
    static var originDrift = 0
    /// 这次启动时把存下的位置改过（旧版窗口被系统压到菜单栏下，画面比存的位置低；或者头顶伸进了菜单栏）
    private(set) var migratedPosition = false

    init(pet: Pet, scale: CGFloat, position: CGPoint?, legacyPosition: Bool = false) {
        self.pet = pet
        self.scale = scale
        window = PetPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        view = PetView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = true   // 浮动面板层级：在普通窗口之上，不盖菜单栏
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.ignoresMouseEvents = true
        view.wantsLayer = true
        view.controller = self
        window.contentView = view

        // 接触阴影：很淡的椭圆，压在猫脚下
        shadow.type = .radial
        shadow.startPoint = CGPoint(x: 0.5, y: 0.5)
        shadow.endPoint = CGPoint(x: 1, y: 1)
        shadow.locations = [0, 0.45, 1]
        view.layer?.addSublayer(shadow)

        sprite.contentsGravity = .resize
        sprite.minificationFilter = .trilinear
        sprite.magnificationFilter = .linear
        sprite.anchorPoint = .zero
        box.addSublayer(sprite)
        applyRim()
        view.layer?.addSublayer(box)
        if PetController.hiddenForTest { window.alphaValue = 0 }

        layoutWindow()
        if let p = position { pos = p } else { pos = PetController.defaultPosition(index: 0) }
        clampToScreen()
        applyWindowOrigin()
        // 现成的帧缓存全部开好；待机动作没有缓存就当场转，其余的在后台一张一张转
        loadedPx = wantPx
        if let idle = pet.clips["idle"] { pet.prepareNow([idle], px: loadedPx) }
        pet.warmUp(px: loadedPx)
        // 待机动作的高度现在知道了：再限制一次（头顶不伸进菜单栏）
        let saved = pos
        if legacyPosition, position != nil {
            // 旧版存的位置：当时窗口顶被系统压在菜单栏下沿，用户看到的猫比存的位置低这么多。按看到的位置来
            let over = pos.y - ground + winSize.height - topLimitScreen().visibleFrame.maxY
            if over > 0.5 { pos.y -= over }
        }
        // 帧图是 sRGB 的：窗口也标成 sRGB，换帧时就不用在主线程上把整帧转成显示器的颜色（改由窗口服务器在显卡上做，颜色不变）
        window.colorSpace = .sRGB
        clampToScreen()
        migratedPosition = pos != saved
        applyWindowOrigin()
        bigIn = Double.random(in: 40...150)
        enterSit()
        window.orderFrontRegardless()
    }

    static func defaultPosition(index: Int) -> CGPoint {
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        // 拉开摆：相邻两只隔 340 点（各自往两边走一趟的余地），屏幕窄就均分
        let gap = min(340, max((vf.width - 340) / 3, 200))
        let x = vf.maxX - 220 - CGFloat(index) * gap
        return CGPoint(x: max(vf.minX + 120, x), y: vf.minY)
    }

    func close() {
        bubble.hideNow()
        window.orderOut(nil)
    }

    // MARK: 上场、退场（菜单里勾选、取消勾选宠物）

    private(set) var retiring = false
    private var retireFade: Double = -1       // ≥0：已经在渐隐，过了多少秒
    private var retireLeft: Double = 0        // 退场动作最多等这么久，到点直接渐隐
    private var afterRetire: (() -> Void)?
    private var appearT: Double = -1          // ≥0：正在渐显
    private(set) var shownOpacity: CGFloat = 1
    static let fadeTime = 0.35

    /// 退场：把现在动作的 exit 播完（没有就直接），渐隐，然后关窗。会话和气泡已经交给别的猫了。
    func retire(_ done: @escaping () -> Void) {
        guard !retiring else { return }
        retiring = true
        afterRetire = done
        retireLeft = 2.5
        appearT = -1
        bubble.setSpec(nil)
        bubble.hideNow()
        session = nil
        shownState = nil
        stateMark = nil
        replayName = nil
        if dragging { mouseUp(save: false) }
        pressed = false
        window.ignoresMouseEvents = true
        if activity == .walk { retireFade = 0 }       // 走着的直接边走边隐
        else { leave { [weak self] in if let s = self, s.retireFade < 0 { s.retireFade = 0 } } }
    }

    /// 上场：渐显
    func appear() {
        appearT = 0
        setOpacity(0)
    }

    private func setOpacity(_ a: CGFloat) {
        shownOpacity = a
        window.alphaValue = (PetController.hiddenForTest && !stageShown) ? 0 : a
    }

    /// 真截屏：全透明运行时让这一只临时显形几秒（连它的气泡）
    var stageShown = false { didSet { bubble.stageShown = stageShown; setOpacity(shownOpacity) } }

    private func fadeTick(_ dt: Double) {
        if appearT >= 0 {
            appearT += dt
            setOpacity(CGFloat(min(appearT / PetController.fadeTime, 1)))
            if appearT >= PetController.fadeTime { appearT = -1 }
        }
        guard retiring else { return }
        if retireFade < 0 {
            retireLeft -= dt
            if retireLeft <= 0 { retireFade = 0 }
            return
        }
        retireFade += dt
        setOpacity(CGFloat(max(1 - retireFade / PetController.fadeTime, 0)))
        if retireFade >= PetController.fadeTime, let f = afterRetire {
            afterRetire = nil
            close()
            f()
        }
    }

    /// 放到指定位置（上场时挑的空位）
    func place(_ p: CGPoint) {
        pos = p
        clampToScreen()
        applyWindowOrigin()
    }

    var isVisibleOnScreen: Bool { window.isVisible }

    // MARK: 布局

    private var winSize: CGSize {
        // 容得下这只猫所有动作（各自的格子 × 各自的倍率，左右翻转也算），哪个动作都不裁
        let w = max(ceil(pet.reachX * scale) * 2 + 8, 170)
        let h = ceil(pet.reachUp * scale * 1.02) + ground + 4
        return CGSize(width: w, height: h)
    }

    /// 脚下留给接触阴影的空间（也要容得下格子里落地点以下的那一截）
    private var ground: CGFloat { max(16, ceil(pet.reachDown * scale) + 2) }

    // MARK: 按需加载

    /// 现在需要的清晰度：显示大小 × 猫所在屏幕的像素密度。非 Retina 屏只会用到 1 倍图
    private var wantPx: CGFloat {
        let screen = NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(pos) } ?? NSScreen.main
        return scale * (screen?.backingScaleFactor ?? 2)
    }
    private var loadedPx: CGFloat = 0
    private var loadToken = 0
    private var sweepIn: Double = 1

    /// 这些动作都备好了再做 body：帧缓存开好（第一次要转换），并且各自开头几帧解成了位图。
    /// 没好之前猫照旧待机，主线程不等。等的过程中又来了新的请求（状态变了、开始拖了），旧的作废。
    private func whenReady(_ clips: [Clip], _ body: @escaping () -> Void) {
        loadToken += 1
        let t = loadToken
        primed = []
        pet.prepare(clips, px: loadedPx) { [weak self] in
            guard let self = self, self.loadToken == t, clips.allSatisfy({ $0.ready }) else { return }
            self.primed = clips.map { ($0, Array(0..<min($0.count, PetController.headFrames))) }
            self.primedToken = t
            self.pump()
            var left = clips.count
            for c in clips {
                guard let st = c.sheet.store else { left -= 1; continue }
                st.whenLoaded(c.head(PetController.headFrames)) { [weak self] in
                    left -= 1
                    guard left == 0, let self = self, self.loadToken == t else { return }
                    body()
                    self.pump()
                }
            }
            if left == 0, clips.isEmpty { body() }
        }
    }

    // MARK: 边播边解码

    /// 当前帧往前备多少帧、开头留多少帧
    static let lookAhead = 10
    static let headFrames = 6
    static let stateHead = 12
    private var primed: [(Clip, [Int])] = []
    private var primedToken = -1
    private var touched: [ObjectIdentifier: FrameStore] = [:]
    private var finishing = false             // 只播一次的动作播到一半来了新状态：播完再进当时的会话状态
    private var enterMain: Clip?              // 正在播 enter 段：后面接的主动作
    private var resumeAfter: (Clip, Int)?     // 正在插播（走路中回头看）：播完接回哪个动作的第几帧
    /// 自测统计：该换帧了位图还没解好的次数（那一刻画面停在上一帧）
    static var missTicks = 0
    static var missLog: [String] = []
    static var framesShown = 0
    static var frameErrs: [Double] = []       // 相邻两帧实际间隔和素材标的间隔差多少（毫秒）
    static var stateLatency: [[String: Any]] = []
    private var stateMark: (CFTimeInterval, String)?

    /// 现在该留着哪些帧：当前帧往后十来帧（循环的绕回去），加上接下来马上会切到的动作的开头几帧。
    /// 其余的帧不留位图。每一拍都算一遍，交给各图集的 FrameStore。
    private var pumpKey: [Int] = []
    private var pumpAt: Double = 0
    private func pump() {
        // 大多数拍什么都没变（同一帧还没播完）：不重算。隔半秒无条件重算一次（后台刚转好的缓存这时接上）
        var flags = 0
        if backward { flags |= 1 }
        if looping { flags |= 2 }
        if frozen { flags |= 4 }
        if exiting { flags |= 8 }
        if lookArmed { flags |= 16 }
        if session != nil { flags |= 32 }
        if activity == .sit { flags |= 64 }
        if activity == .walk { flags |= 128 }
        if flip { flags |= 256 }
        flags |= PetController.lean << 10
        let clipKey: Int = clip.map { ObjectIdentifier($0).hashValue } ?? 0
        let mainKey: Int = enterMain.map { ObjectIdentifier($0).hashValue } ?? 0
        let resumeKey: Int = resumeAfter?.1 ?? -1
        let key: [Int] = [clipKey, frame, loadToken, primedToken, flags, mainKey, resumeKey]
        let pumpNow = CACurrentMediaTime()
        if key == pumpKey, pumpNow - pumpAt < 0.5 { return }
        pumpKey = key
        pumpAt = pumpNow
        var want: [(Clip, [Int])] = []
        if let c = clip {
            if frozen {
                want.append((c, [frame]))
            } else if activity == .sit, !looping {
                // 停在一帧上眨眼：就这几帧
                want.append((c, [frame, idleRest(c) ?? 0] + (pet.idle?.blinkFrames ?? []).filter { $0 >= 0 && $0 < c.count }))
            } else {
                var list = [frame]
                var f = frame
                for _ in 0..<PetController.lookAhead {
                    let last = backward ? 0 : c.count - 1
                    if f != last { f += backward ? -1 : 1 } else if looping { f = backward ? c.count - 1 : 0 } else { break }
                    if f == frame { break }
                    list.append(f)
                }
                // 往回的几帧：停在最后一帧、随时可能倒放起身的多留一些
                let behind = ((c.exit == Clip.reverseExit || enterMain != nil) && !backward) ? 8 : 2
                f = frame
                for _ in 0..<behind {
                    f += backward ? 1 : -1
                    if f < 0 || f >= c.count { break }
                    list.append(f)
                }
                want.append((c, list))
                // 接下来会切到谁
                let n = PetController.headFrames
                if let m = enterMain { want.append((m, Array(0..<min(m.count, n)))) }
                if let r = resumeAfter { want.append((r.0, (0..<n).map { (r.1 + $0) % r.0.count })) }
                if enterMain == nil, resumeAfter == nil, !exiting, let l = pet.link(c, exit: true, flip: flip) {
                    want.append((l.clip, Array(0..<min(l.clip.count, n))))
                }
                if activity == .walk, lookArmed, let lb = pet.inserts[c.name] { want.append((lb, Array(0..<min(lb.count, n)))) }
            }
        }
        if let idle = pet.clips["idle"], clip !== idle || looping {
            if let rest = idleRest(idle) { want.append((idle, [rest])) }
            else { want.append((idle, Array(0..<min(idle.count, PetController.headFrames)))) }
        }
        // 手上有会话：“做完了”“出错了”随时会来，开头十几帧一直备着，状态一到当拍起播（系统内存吃紧时不备）
        if session != nil, PetController.lean == 0 {
            for name in ["jumping", "failed"] {
                guard let c = pet.clips[name], c !== clip else { continue }
                let first = pet.link(c, exit: false, flip: false)?.clip ?? c
                want.append((first, Array(0..<min(first.count, PetController.stateHead))))
            }
        }
        if primedToken == loadToken, PetController.lean == 0 { want.append(contentsOf: primed) }
        // 屏幕黑着：只留屏幕上这一帧，亮起来的那一拍再把前后的帧解回来
        if PetController.lean >= 2 { want = clip.map { [($0, [min(frame, $0.count - 1)])] } ?? [] }
        var per: [ObjectIdentifier: (FrameStore, [Int])] = [:]
        for (c, frames) in want {
            guard let st = c.sheet.store else { continue }
            let id = ObjectIdentifier(st)
            var cur = per[id] ?? (st, [])
            for f in frames where f >= 0 && f < c.cells.count && !cur.1.contains(c.cells[f]) { cur.1.append(c.cells[f]) }
            per[id] = cur
        }
        for (id, st) in touched where per[id] == nil { st.request([]) }
        touched = [:]
        for (id, v) in per {
            v.0.request(v.1)
            touched[id] = v.0
        }
    }

    /// 现在解码着多少帧、多少字节（自测用）
    var decodedNow: (frames: Int, bytes: Int) {
        var n = 0, b = 0
        for s in pet.sheets { if let st = s.store { n += st.frames.count; b += st.decodedBytes } }
        return (n, b + (shownDecoded?.bytes ?? 0))
    }

    /// 显示大小或屏幕像素密度变了：缓存按新的清晰度重来
    private func reloadPixels() {
        loadToken += 1
        loadedPx = wantPx
        touched = [:]
        primed = []
        pet.resetCaches()
        if let idle = pet.clips["idle"] { pet.prepareNow([idle], px: loadedPx) }
        pet.warmUp(px: loadedPx)
        // 头顶多高是按清晰度量的，换了清晰度会差不到 1 点：按新量的再限制一次，不然要等下次拖动才挪过去
        if !dragging { clampToScreen(); applyWindowOrigin() }
        shownClip = nil
        cancelTransitions()
        enterSit()
        if !isFree { enterState(previous: nil) }
    }

    /// 每秒看一眼清晰度要不要换
    private func housekeep(_ dt: Double) {
        sweepIn -= dt
        if sweepIn <= 0 {
            sweepIn = 1
            if !dragging, abs(wantPx - loadedPx) > 0.01 { reloadPixels() }
        }
    }

    private func layoutWindow() {
        let s = winSize
        window.setContentSize(s)
        view.frame = NSRect(origin: .zero, size: s)
    }

    private func applyWindowOrigin() {
        let s = winSize
        let o = NSPoint(x: (pos.x - s.width / 2).rounded(), y: (pos.y - ground).rounded())
        window.setFrameOrigin(o)
        if window.frame.origin != o { PetController.originDrift += 1 }
    }

    /// 落地点在屏幕上实际画在哪：按窗口真实位置算（画面就是相对窗口摆的），不按 pos
    var drawnFeet: CGPoint {
        let f = window.frame
        return CGPoint(x: f.minX + winSize.width / 2, y: f.minY + ground)
    }

    /// 猫头顶不许超过哪块屏幕的可用区域上沿：落地点所在的屏幕；落在屏幕之间的空当里就取横向对得上、离得最近的
    private func topLimitScreen() -> NSScreen {
        let all = NSScreen.screens
        if let s = all.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(pos) }) { return s }
        let col = all.filter { pos.x >= $0.frame.minX - 1 && pos.x <= $0.frame.maxX + 1 }
        func dist(_ s: NSScreen) -> CGFloat { max(s.frame.minY - pos.y, pos.y - s.frame.maxY, 0) }
        return (col.isEmpty ? all : col).min { dist($0) < dist($1) } ?? NSScreen.main ?? all[0]
    }

    /// 坐着时头顶离落地点多高（点）。待机动作的数据还没读到时返回 nil
    private var sitTop: CGFloat? {
        guard let c = pet.clips["idle"], !c.tops.isEmpty else { return nil }
        return max(c.anchor.y - c.topMin, 0) * scale * c.relScale
    }

    private func currentScreenFrame() -> NSRect {
        for s in NSScreen.screens where s.frame.insetBy(dx: -1, dy: -1).contains(pos) { return s.visibleFrame }
        return NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    }

    private func clampToScreen() {
        var union = NSRect.null
        for s in NSScreen.screens { union = union.union(s.frame) }
        if union.isNull { return }
        let half = pet.cell.width * scale / 2
        pos.x = min(max(pos.x, union.minX + half), union.maxX - half)
        pos.y = min(max(pos.y, union.minY), union.maxY - pet.cell.height * scale * 0.5)
        // 坐着的猫整只留在可用区域里：头顶不伸进菜单栏、不伸出屏幕上沿
        if let h = sitTop, !NSScreen.screens.isEmpty {
            let vf = topLimitScreen().visibleFrame
            if pos.y > vf.maxY - h - 2 { pos.y = max(vf.maxY - h - 2, vf.minY) }
        }
    }

    func setScale(_ s: CGFloat) {
        scale = s
        layoutWindow()
        clampToScreen()
        applyWindowOrigin()
        reloadPixels()
        render()
        snapHead()
    }

    func resetPosition(index: Int) {
        pos = PetController.defaultPosition(index: index)
        applyWindowOrigin()
        if isFree { enterSit() }
    }

    // MARK: 画面

    private func render() {
        guard let c = clip, frame < c.count else { return }
        if occluded { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if shownClip !== c || shownFrame != frame || shownFlip != flip {
            var d = c.decoded(frame)
            if d == nil, shownClip == nil { d = c.sheet.store?.loadNow(c.cells[frame]) }   // 屏幕上还什么都没有：当场解这一帧
            if let d = d {
                let now = CACurrentMediaTime()
                // 连着播的下一帧：实际隔了多久，和素材标的差多少
                if shownClip === c, !frozen, contiguous, shownFrame >= 0, shownFrame < c.count,
                   frame == shownFrame + (backward ? -1 : 1) || (looping && frame == (backward ? c.count - 1 : 0)),
                   !(activity == .sit && !looping) {
                    PetController.frameErrs.append((now - shownAt - c.durations[shownFrame]) * 1000)
                    if now - shownAt - c.durations[shownFrame] > 0.02, PetController.missLog.count < 200 {
                        PetController.missLog.append("late \(pet.id) \(c.name)#\(shownFrame)->\(frame) nominal=\(Int(c.durations[shownFrame] * 1000)) actual=\(Int((now - shownAt) * 1000)) back=\(backward)")
                    }
                    if PetController.frameErrs.count > 60000 { PetController.frameErrs.removeFirst(30000) }
                }
                if let m = stateMark, m.1 == c.name, !backward, !exiting {
                    PetController.stateLatency.append(["pet": pet.id, "clip": c.name, "ms": (now - m.0) * 1000])
                    stateMark = nil
                }
                let k = scale * c.relScale
                box.anchorPoint = CGPoint(x: c.anchor.x / c.cell.width, y: 1 - c.anchor.y / c.cell.height)
                box.bounds = CGRect(x: 0, y: 0, width: c.cell.width * k, height: c.cell.height * k)
                box.position = CGPoint(x: winSize.width / 2, y: ground)
                sprite.contents = d.image
                sprite.frame = CGRect(x: d.box.minX * k, y: (c.cell.height - d.box.maxY) * k, width: d.box.width * k, height: d.box.height * k)
                shownClip = c
                shownFrame = frame
                shownFlip = flip
                shownDecoded = d
                shownAt = now
                contiguous = true
                PetController.framesShown += 1
            } else {
                PetController.missTicks += 1
                if PetController.missLog.count < 200 { PetController.missLog.append("\(pet.id) \(c.name)#\(frame) \(activity) shown=\(shownClip?.name ?? "-")#\(shownFrame)") }
            }
        }
        var breath: CGFloat = 1
        if activity == .sit, let b = pet.idle?.breath, let amp = b.scaleY, amp > 0 {
            let now = CACurrentMediaTime()
            if appliedBreath < 0 || now - breathAt >= PetController.breathStep {
                breath = 1 + CGFloat(amp) * CGFloat(sin(breathPhase))
                breathAt = now
            } else {
                breath = appliedBreath
            }
        }
        if breath != appliedBreath || shownFlip != appliedFlip {
            box.setAffineTransform(CGAffineTransform(scaleX: shownFlip ? -1 : 1, y: breath))
            appliedBreath = breath
            appliedFlip = shownFlip
        }
        updateShadow(snap: false)
        CATransaction.commit()
    }

    /// 鼠标（屏幕坐标）是否落在猫身上不透明的地方（按屏幕上实际显示的那一帧）
    func hit(screenPoint p: CGPoint) -> Bool {
        guard let c = shownClip, let d = shownDecoded else { return false }
        let k = scale * c.relScale
        // 按窗口实际所在的位置算，和屏幕上看到的那只猫永远一致
        let feet = drawnFeet
        var dx = (p.x - feet.x) / k
        let dy = (p.y - feet.y) / k
        if shownFlip { dx = -dx }
        let x = c.anchor.x + dx, y = c.anchor.y - dy
        if x < 0 || y < 0 || x >= c.cell.width || y >= c.cell.height { return false }
        return d.opaque(x: Int(x), y: Int(y))
    }

    /// 脚下的接触阴影：宽度跟着贴地那一段走，离地越高越小越淡
    private func updateShadow(snap: Bool) {
        guard let c = clip, frame < c.footSpans.count else { return }
        let k = scale * c.relScale
        let span = c.footSpans[frame]
        var w = max((span.1 - span.0) * 1.1 * k, 40 * scale)
        var cx = ((span.0 + span.1) / 2 - c.anchor.x) * k
        if flip { cx = -cx }
        let lift = max(c.anchor.y - c.bottoms[frame], 0) * k
        let f = max(0.35, 1 - lift / (60 * scale))
        w *= f
        if snap || shadowW == 0 {
            shadowW = w; shadowX = cx; shadowLift = f
        } else {
            // 低通，免得逐帧抖。按实际隔了多久算（60 拍时每拍正好是原来的 0.25），所以拍子疏一点时到位的快慢不变
            let now = CACurrentMediaTime()
            let a = CGFloat(1 - pow(0.75, min(max((now - shadowAt) * 60, 0.5), 8)))
            shadowW += (w - shadowW) * a
            shadowX += (cx - shadowX) * a
            shadowLift += (f - shadowLift) * a
        }
        shadowAt = CACurrentMediaTime()
        shadowBusy = abs(w - shadowW) > 0.2 || abs(cx - shadowX) > 0.2 || abs(f - shadowLift) > 0.003
        let dark = forcedDark ?? PetController.sysDark
        if rimDark != dark { applyRim() }
        let a = CGFloat(dark ? 0.3 : 0.22) * shadowLift
        let h = shadowW * 0.18
        // 颜色和位置没变（低通已经收敛）就不再设：每设一次渐变层都要重画
        if snap || abs(a - shadowAppliedA) > 0.003 {
            shadow.colors = [NSColor.black.withAlphaComponent(a).cgColor,
                             NSColor.black.withAlphaComponent(a * 0.45).cgColor,
                             NSColor.black.withAlphaComponent(0).cgColor]
            shadowAppliedA = a
        }
        let fr = CGRect(x: winSize.width / 2 + shadowX - shadowW / 2, y: ground - h / 2 + 1, width: shadowW, height: h)
        let old = shadowAppliedFrame
        if snap || old.isNull || abs(fr.minX - old.minX) > 0.2 || abs(fr.minY - old.minY) > 0.2 || abs(fr.width - old.width) > 0.2 || abs(fr.height - old.height) > 0.2 {
            shadow.frame = fr
            shadowAppliedFrame = fr
        }
    }

    // MARK: 轮廓光
    //
    // 深色的猫在深色背景上身子会和背景融在一起。给猫垫一圈很淡、很柔的浅色光晕：
    // 就是精灵图层自己的阴影，颜色换成白、不偏移，所以它严格跟着这一帧的轮廓往外晕开，猫身上不受影响。
    // 一直开着，不去猜背景深浅（猜就得读屏幕，要屏幕录制权限）：白色的光晕在浅色背景上本来就看不出来，
    // 背景越暗越显，正好是需要它的时候。系统是深色外观时略强一点。
    // 鼠标命中只看精灵自己的透明度表，光晕不算可点；接触阴影是另一个图层，不受影响。
    static var rimOn = true
    static var rimRadius: CGFloat = 4         // 点（不随显示大小变：它是“屏幕上晕开多宽”）
    static var rimOpacityDark: Float = 0.42
    static var rimOpacityLight: Float = 0.3

    func applyRim() {
        let dark = forcedDark ?? (NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.shadowColor = NSColor.white.cgColor
        sprite.shadowOffset = .zero
        sprite.shadowRadius = PetController.rimRadius
        sprite.shadowOpacity = PetController.rimOn ? (dark ? PetController.rimOpacityDark : PetController.rimOpacityLight) : 0
        rimDark = dark
        CATransaction.commit()
    }
    private var rimDark: Bool?

    // MARK: 气泡跟着猫头

    private var headOff = CGPoint.zero        // 气泡现在用的头顶位置（相对落地点，已平滑）
    private var headGoal = CGPoint.zero       // 它正在靠过去的位置
    private var headLast = CGPoint.zero       // 上一帧量到的头顶
    private var headAway: Double = 0          // 量到的头顶离目标超过 10 点已经持续多久
    private var headStill: Double = 0         // 量到的头顶多久没动了
    private var headReady = false

    /// 气泡该指的地方（屏幕坐标）：猫头顶，低通平滑过，不跟着眨眼、呼吸、迈步抖。
    var headPoint: CGPoint { CGPoint(x: pos.x + headOff.x, y: pos.y + headOff.y) }

    /// 猫头正要去的最高处，和坐着时头顶的高度（屏幕坐标）：列表放哪边、能多高按它们算
    var headCeiling: CGFloat { pos.y + max(headOff.y, headGoal.y) }
    var sitHeadY: CGFloat { pos.y + (sitTop ?? headOff.y) }

    /// 这一帧画面里猫的最高点（屏幕坐标），自测量“尾巴尖离猫多远”用
    var frameTop: CGPoint { let p = measuredHead(frame: frame); return CGPoint(x: pos.x + p.x, y: pos.y + p.y) }

    private func measuredHead(frame f: Int, top: CGFloat? = nil) -> CGPoint {
        guard let c = clip, !c.tops.isEmpty else { return CGPoint(x: 0, y: pet.cell.height * scale) }
        let i = min(max(f, 0), c.tops.count - 1)
        let k = scale * c.relScale
        var dx = (c.headXs[i] - c.anchor.x) * k
        if flip { dx = -dx }
        return CGPoint(x: dx, y: max(c.anchor.y - (top ?? c.tops[i]), 0) * k)
    }

    /// 这一刻气泡想去的头顶位置：
    /// 跳跃这类离地的动作：整段动作里头顶的最高点，动作一开始就让到那里、全程不动（不跟着猫一蹦一蹦）；
    /// 连续循环的动作（走路、长循环的待机）同样按整段最高点，一个稳定值；
    /// 其余按当前帧，所以停在最后一帧的动作（出错了趴下）停住后气泡会降下来贴着猫。
    private func wantedHead() -> CGPoint {
        guard let c = clip else { return measuredHead(frame: 0) }
        if c.airborne { return measuredHead(frame: 0, top: c.topMin) }
        if looping, c.count > 1 { return measuredHead(frame: 0, top: c.topMin) }
        return measuredHead(frame: frame)
    }

    private func snapHead() {
        let w = wantedHead()
        headOff = w; headGoal = w; headLast = w
        headAway = 0; headStill = 0
        headReady = true
    }

    /// 气泡不压到猫：猫头往上超过 4 点（尾巴尖离猫头本来有 6 点）就不等、马上让开，并且让得快。
    /// 往下或左右：变化超过 10 点并且持续 0.3 秒以上才挪，挪的时候低通跟随，时间常数 0.25 秒，
    /// 所以眨眼、呼吸、迈步不会让它抖。画面停住 0.6 秒后对齐到当前帧，保证静止时尾巴尖离猫 6 点。
    /// 跳跃这类离地的动作，目标从第一帧起就是整段的最高点：气泡约 0.25 秒平稳升上去，之后不动，跳完再慢慢落回。
    /// 例外：鼠标正停在气泡上、或者气泡里的输入框正在输入时，气泡一点不动（宁可猫头被盖住一点，免得点错按钮）。
    private func trackHead(_ dt: Double) {
        if !headReady || PetController.reduceMotion { snapHead(); return }
        if bubble.holdsStill { headAway = 0; headStill = 0; headBusy = false; return }
        let w = wantedHead()
        if abs(w.x - headLast.x) < 0.5, abs(w.y - headLast.y) < 0.5 { headStill += dt } else { headStill = 0; headLast = w }
        let far = abs(w.y - headGoal.y) > 10 || abs(w.x - headGoal.x) > 10
        headAway = far ? headAway + dt : 0
        if w.y > headGoal.y + 4 {
            // 猫头要顶到气泡了（坐起来、站起来、要起跳）：不等，马上让开
            headGoal = w
            headAway = 0
        } else if headAway >= 0.3 {
            headGoal = w
            headAway = 0
        } else if headStill >= 0.6, abs(w.y - headGoal.y) > 0.5 || abs(w.x - headGoal.x) > 0.5 {
            headGoal = w
        }
        let a = CGFloat(1 - exp(-dt / 0.25))
        // 往上让得快，往下落得慢。跳跃是提前让位，不赶时间，约 0.25 秒平稳到位
        let up = CGFloat(1 - exp(-dt / ((clip?.airborne ?? false) ? 0.06 : 0.05)))
        headOff.x += (headGoal.x - headOff.x) * a
        headOff.y += (headGoal.y - headOff.y) * (headGoal.y > headOff.y ? up : a)
        if abs(headGoal.x - headOff.x) < 0.2, abs(headGoal.y - headOff.y) < 0.2 { headOff = headGoal }
        headBusy = headOff != headGoal
    }

    // MARK: 播放

    private func start(_ c: Clip, loop: Bool, flip: Bool = false, hold: Bool = false,
                       backward: Bool = false, from: Int? = nil, then: (() -> Void)? = nil) {
        guard c.ready else {                      // 像素被放掉了（不该发生）：退回待机，不卡在空画面上
            onFinish = nil
            if c.name != "idle" { enterSit() }
            return
        }
        PetController.kick?()
        logCut(to: c, frame: from ?? (backward ? c.count - 1 : 0))
        clip = c
        finishing = false
        contiguous = false
        self.backward = backward
        walkEnding = false
        walkActive = false
        enterMain = nil
        resumeAfter = nil
        frame = min(max(from ?? (backward ? c.count - 1 : 0), 0), c.count - 1)
        frameT = 0
        looping = loop
        holdLast = hold
        onFinish = then
        self.flip = flip
        render()
    }

    private func advance(_ dt: Double) {
        guard let c = clip else { return }
        frameT += dt
        if settleTo != nil {
            settleLeft -= dt
            if settleLeft <= 0 || !looping { finishSettle(); return }      // 兜底：不该发生，但绝不让状态卡在等的路上
        }
        var guardCount = 0
        while frameT >= c.durations[frame] && guardCount < 64 {
            guardCount += 1
            frameT -= c.durations[frame]
            let last = backward ? 0 : c.count - 1
            if frame != last {
                frame += backward ? -1 : 1
                if settleTo == frame { finishSettle(); return }
            } else if looping {
                frame = backward ? c.count - 1 : 0
                if settleTo == frame { finishSettle(); return }
            } else {
                frameT = 0
                let f = onFinish
                onFinish = nil
                if !holdLast || f != nil {
                    f?()
                    if f == nil { enterSit() }
                }
                return
            }
        }
        render()
    }

    // MARK: 衔接（pet.json 里的 enter / exit）

    /// 开始一个动作：它有 enter 就先播那一段（跟主动作同一个翻转方向），再做 main
    private func begin(_ c: Clip, flip: Bool = false, main: @escaping () -> Void) {
        guard let l = pet.link(c, exit: false, flip: flip), l.clip.ready else { main(); return }
        activity = .clip
        start(l.clip, loop: false, flip: l.flip, then: main)
        enterMain = c
    }

    /// 离开现在的动作再做 next：现在的动作有 exit 就先把它播完。
    /// exit 是 "reverse" 时从当前这一帧往回倒放到第 0 帧（停在最后一帧的“出错了”就是整段倒放）。
    /// exit 播的过程中又叫了一次，只换掉 next，不重播。
    private func leave(_ next: @escaping () -> Void) {
        if exiting { afterExit = next; return }
        settle { [weak self] in self?.leaveNow(next) }
    }

    // 离开连续循环的动作（干活中、等你、长循环的待机）：不在半截上硬切。
    // 先等它播回第 0 帧；1 秒内回不去，就在这 1 秒里会播到的帧中挑轮廓和第 0 帧最像的那一帧（“安静帧”），
    // 播到那一帧开始的那一刻再接。气泡不等这个（它由会话状态直接驱动），只是猫的动作晚一点跟上。
    // 走路不走这条路：走路有自己的“走完这一圈再转身”。拖动、定格是直接打断，也不等。
    private var settleTo: Int?
    private var afterSettle: (() -> Void)?
    private var settleLeft: Double = 0
    static var settleLog: [[String: Any]] = []

    /// weak = 闲时动作这类可有可无的：已经有别的在等了就算了，不顶掉人家
    private func settle(weak: Bool = false, _ body: @escaping () -> Void) {
        if settleTo != nil {
            if !weak { afterSettle = body }
            return
        }
        guard !dragging, !frozen, looping, !backward, activity != .walk, let c = clip, c.count > 1 else { body(); return }
        let p = c.quietPlan(frame: frame, frameT: frameT)
        if PetController.settleLog.count < 500 {
            PetController.settleLog.append(["pet": pet.id, "clip": c.name, "from": frame, "to": p.frame, "waitMs": p.wait * 1000, "diff": p.diff])
        }
        if p.wait <= 0 { body(); return }
        settleTo = p.frame
        afterSettle = body
        settleLeft = p.wait + 0.3
        settleBegan = CACurrentMediaTime()
    }
    private var settleBegan: CFTimeInterval = 0

    private func finishSettle() {
        if PetController.settleLog.count < 500 {
            PetController.settleLog.append(["pet": pet.id, "clip": clip?.name ?? "", "arrivedAt": frame, "planned": settleTo ?? -1,
                                            "actualWaitMs": (CACurrentMediaTime() - settleBegan) * 1000])
        }
        let f = afterSettle
        settleTo = nil
        afterSettle = nil
        f?()
    }

    private func leaveNow(_ next: @escaping () -> Void) {
        if exiting { afterExit = next; return }
        guard !dragging, !frozen, activity != .sit, let c = clip, let x = c.exit else { next(); return }
        let seg: Clip
        var from: Int? = nil
        var segFlip = flip
        if x == Clip.reverseExit {
            if frame == 0 { next(); return }
            seg = c
            from = frame
        } else if let l = pet.link(c, exit: true, flip: flip), l.clip.ready {
            seg = l.clip
            segFlip = l.flip
        } else { next(); return }
        exiting = true
        afterExit = next
        activity = .clip
        start(seg, loop: false, flip: segFlip, backward: x == Clip.reverseExit, from: from, then: { [weak self] in
            guard let self = self else { return }
            self.exiting = false
            let f = self.afterExit
            self.afterExit = nil
            f?()
        })
    }

    /// 拖动、定格：直接打断，不播 exit
    private func cancelTransitions() {
        exiting = false
        afterExit = nil
        finishing = false
        walkEnding = false
        settleTo = nil
        afterSettle = nil
    }

    // MARK: 行为

    /// 不用为会话摆姿势：没有会话、会话空闲、这轮说完了没在问你、只剩后台任务在跑。这时猫自己玩，不招手
    private var isFree: Bool {
        guard let st = session?.state else { return true }
        return st == .quiet || st == .finished || st == .background
    }

    private func enterSit() {
        activity = .sit
        walkActive = false
        sitLeft = Double.random(in: 15...45)
        guard let idle = pet.clips["idle"] else { return }
        if let rest = idleRest(idle) {
            if clip !== idle { logCut(to: idle, frame: rest) }
            finishing = false
            clip = idle
            frame = rest
            frameT = 0
            flip = false
            backward = false
            looping = false
            onFinish = nil
            enterMain = nil
            resumeAfter = nil
            blinkSeq = []
            scheduleBlink()
            render()
        } else {
            start(idle, loop: true)
            activity = .sit
        }
    }

    /// 待机时停在哪一帧（再加眨眼、呼吸）；nil = 循环播放整行。
    /// 顶层 idle 块里 blinkFrames 非空：按眨眼模式，停在 restFrame，隔几秒把 blinkFrames 播一遍
    /// （不管 idle 行有没有标 loop：那几帧是“一次眨眼”，整行循环就成了不停眨眼）。
    /// blinkFrames 为空或没写：idle 行标了 loop、或者帧数多于 8，循环播整行；否则停在 restFrame。
    /// 系统开了“减少动态效果”时一律停在 restFrame。
    private func idleRest(_ idle: Clip) -> Int? {
        let rest = pet.idle?.restFrame.flatMap { $0 >= 0 && $0 < idle.count ? $0 : nil } ?? 0
        if !(pet.idle?.blinkFrames ?? []).filter({ $0 >= 0 && $0 < idle.count }).isEmpty { return rest }
        if idle.explicitLoop || idle.count > 8 {
            return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? rest : nil
        }
        return rest
    }

    private func scheduleBlink() {
        let r = pet.idle?.blinkEveryMs ?? [3000, 7000]
        let lo = (r.first ?? 3000) / 1000, hi = max((r.last ?? 7000) / 1000, lo + 0.1)
        blinkIn = Double.random(in: lo...hi)
    }

    private func idleTick(_ dt: Double) {
        if let b = pet.idle?.breath, let period = b.periodMs, period > 0 {
            breathPhase += dt * 2 * Double.pi / (period / 1000)
            if breathPhase > 2 * Double.pi { breathPhase -= 2 * Double.pi }
        }
        guard let idle = pet.clips["idle"] else { return }
        if let rest = idleRest(idle) {
            if clip !== idle || looping { enterSit(); return }      // 中途开了“减少动态效果”
            let frames = (pet.idle?.blinkFrames ?? []).filter { $0 >= 0 && $0 < idle.count }
            if !blinkSeq.isEmpty {
                // 每帧停多久：idle 块写了 blinkFrameMs 就用它，没写按 idle 行里这一帧的 durations
                let step = pet.idle?.blinkFrameMs.map { $0 / 1000 } ?? idle.durations[blinkSeq[0]]
                blinkT += dt
                if blinkT >= step {
                    blinkT = 0
                    blinkSeq.removeFirst()
                    frame = blinkSeq.first ?? rest
                    if blinkSeq.isEmpty { scheduleBlink() }
                }
            } else if !frames.isEmpty, !PetController.reduceMotion {
                blinkIn -= dt
                if blinkIn <= 0 {
                    blinkSeq = frames
                    blinkT = 0
                    frame = frames[0]
                }
            }
            render()
        } else {
            advance(dt)
        }
    }

    private func walkClip(dir: CGFloat) -> (Clip, Bool)? {
        let want = dir > 0 ? "running-right" : "running-left"
        let other = dir > 0 ? "running-left" : "running-right"
        if let c = pet.clips[want] { return (c, false) }
        if let c = pet.clips[other] { return (c, true) }
        return nil
    }

    /// 闲着时做什么：平时安静坐着（呼吸、眨眼）。
    /// 小动作（正面坐姿、不到 1.5 秒：眨眼、动耳朵、歪头、甩尾巴尖）每隔 15–45 秒随机做一个；
    /// 大动作（舔毛、伸懒腰、打滚、走一趟）另外计时，隔 90–240 秒才做一个。
    private var bigIn: Double = 90
    private func isSmall(_ c: Clip) -> Bool {
        guard let idle = pet.clips["idle"] else { return false }
        return c.facing == nil && c.total <= 1.5 && c.cell == idle.cell
    }

    private func chooseNext() {
        sitLeft = Double.random(in: 15...45)     // 备帧要一会儿，这期间照常坐着，不重复抽
        let all = pet.ambient.compactMap { pet.clips[$0] }
        var pick: Clip?
        if bigIn <= 0 {
            bigIn = Double.random(in: 90...240)
            // 大动作占地方（打滚、伸懒腰是侧面的宽格子）：旁边有猫、摆不开的不挑
            // 走路另外计时（见 walkTick），这里只挑原地的大动作
            pick = all.filter { !isSmall($0) && fitsHere($0) }.randomElement()
        } else {
            pick = all.filter { isSmall($0) }.randomElement()
        }
        guard let c = pick else { return }
        whenReady(pet.chain(c)) { [weak self] in
            self?.settle(weak: true) { [weak self] in
                guard let self = self, self.isFree, self.activity == .sit, !self.dragging, !self.pressed, !self.frozen else { return }
                guard self.isSmall(c) || self.fitsHere(c) else { return }      // 等解码的这一会儿旁边来了猫：这次不做了
                self.playOnce(c)
            }
        }
    }

    /// 播一遍（带它的 enter / exit），播完坐下
    private func playOnce(_ c: Clip) {
        activity = .clip
        begin(c) { [weak self] in
            self?.activity = .clip
            self?.start(c, loop: false, then: { [weak self] in self?.leave { [weak self] in self?.enterSit() } })
        }
    }

    // 走路途中回头看一眼（素材里标了 during / atFrame 的行）：一趟最多一次，大约三趟里有一趟
    private var lookArmed = false
    private var lookAfter: Double = 0         // 走了这么久之后，下一次走到 atFrame 那一帧时插播
    private var walkedFor: Double = 0

    // MARK: 闲逛
    //
    // 每只猫自己计时：闲着的猫隔 55–110 秒想走一趟（加上走路本身和排队，平均一分半左右一趟）；
    // 正在“等你回复”的猫隔 150–300 秒短走一圈；“等批准”、干活中、刚做完、出错了的不走。
    // 同一时刻最多一只在走：到点了但别的猫正在走（或正要走），就等它走完；几只同时到点，最久没走过的先走。
    // 所以三只机会均等，也不会三只一起乱走。走不了（两边都不够一整圈、旁边的猫正在做大动作）过十几二十秒再试。
    private var walkIn: Double = Double.random(in: 15...70)
    private(set) var sinceWalk: Double = Double.random(in: 60...180)
    private var walkPendingUntil: Double = -1         // 已经决定走、正在备帧和等动作收尾（按 simClock）
    static var simClock: Double = 0                   // 应用自己的时钟（自测调快时间时跟着快）
    static var walkLog: [(String, Double)] = []       // 自测：每趟走路开始的时刻
    static var maxWalking = 0

    private var mayStroll: Bool { isFree || session?.state == .waiting }
    var aboutToWalk: Bool { PetController.simClock < walkPendingUntil }
    /// 现在这个姿势能不能起身去走：安静坐着，或者正循环播着“等你回复”的动作
    private var restingForStroll: Bool {
        if activity == .sit { return true }
        return activity == .clip && session?.state == .waiting && looping && !exiting && enterMain == nil && settleTo == nil && clip?.name == "waiting"
    }
    /// 没有走路素材的猫哪儿也不去，也不占别的猫的先后顺序
    private var canWalk: Bool { walkClip(dir: 1) != nil }
    private var walkDue: Bool { canWalk && walkIn <= 0 && mayStroll && restingForStroll && !paused && !dragging }

    /// 一趟走完（或被打断）：闲着的坐下；手上有会话的坐下后接回会话状态的动作
    private func strollDone() {
        enterSit()
        if !isFree { enterState(previous: nil) }
    }

    private func walkTick(_ dt: Double) {
        guard canWalk else { return }
        sinceWalk += dt * PetController.tempo
        walkIn -= dt * PetController.tempo
        guard walkIn <= 0, !aboutToWalk else { return }
        let others = (neighbors?() ?? []).filter { $0 !== self && $0.isVisibleOnScreen }
        if others.contains(where: { $0.walkActive || $0.aboutToWalk }) {
            PetController.count("waitedTurn", pet.id)
            walkIn = 2
            return
        }
        if others.contains(where: { $0.walkDue && ($0.sinceWalk, $0.pet.id) > (sinceWalk, pet.id) }) { walkIn = 0.5; return }
        if startWalk(short: !isFree) {
            walkPendingUntil = PetController.simClock + 6
            walkIn = isFree ? Double.random(in: 55...110) : Double.random(in: 150...300)
        } else {
            walkIn = Double.random(in: 15...30)
        }
    }

    private func refuse(_ why: String) {
        PetController.count("refused", pet.id)
        PetController.count("refused:" + why, pet.id)
    }

    private func startWalk(short: Bool = false) -> Bool {
        let vf = currentScreenFrame()
        let half = pet.cell.width * scale / 2
        let lo = vf.minX + half, hi = vf.maxX - half
        guard hi - lo > 200 else { return false }
        // 两个方向各能走多远：到屏幕边，或者到前面那只猫跟前留出间距的地方（它正在走的话，算它整段路）。
        // 有转身收尾的走路只能停在整圈上，所以余地不够一整圈的方向不走；两边都不够，这次就不走。
        var options: [(dir: CGFloat, room: CGFloat, clip: Clip, mirrored: Bool, step: CGFloat?)] = []
        for d in [CGFloat(1), CGFloat(-1)] {
            guard let (c, mirrored) = walkClip(dir: d) else { continue }
            let lim = walkLimit(dir: d, choosing: true).soft
            let edge = d > 0 ? hi : lo
            let room = min(min(lim * d, edge * d) - pos.x * d, 700)
            let step = loopStep(c, mirrored: mirrored)
            if room + 0.5 >= max(step ?? 140 * scale, 41) { options.append((d, room, c, mirrored, step)) }
        }
        guard !options.isEmpty else { refuse(walkClip(dir: 1) == nil && walkClip(dir: -1) == nil ? "noWalkClip" : "noRoom"); return false }
        // 往空处去：左右两边的余地差得多（自己偏在一头、或者被别的猫挤着），多数时候朝空的那一侧走，
        // 落点在空当的中间附近；这样几只猫会慢慢散开，不会越走越挤、最后谁都迈不开。
        // 两边差不多（或者只有一边能走）：随便挑一边，余地大的更常被挑到，走一到若干圈。
        func room(_ d: CGFloat) -> CGFloat { options.first { $0.dir == d }?.room ?? 0 }
        let center = (room(1) - room(-1)) / 2            // 空当的中点在我右边多远（负数 = 左边）
        var o = options[0]
        var dist: CGFloat = 0
        if let toward = options.first(where: { $0.dir == (center >= 0 ? 1 : -1) }),
           abs(center) + 0.5 >= (toward.step ?? 140 * scale), Double.random(in: 0..<1) < 0.8 {
            o = toward
            let want = short ? 0 : abs(center) * CGFloat.random(in: 0.65...1.2)
            if let st = o.step { dist = min(max((want / st).rounded(), 1), max(((o.room + 0.5) / st).rounded(.down), 1)) * st }
            else { dist = min(max(want, min(140 * scale, o.room)), o.room) }
            PetController.count("towardSpace", pet.id)
        } else {
            var pickAt = CGFloat.random(in: 0..<options.reduce(0) { $0 + $1.room })
            for x in options { if pickAt < x.room { o = x; break }; pickAt -= x.room }
            if let st = o.step { dist = CGFloat(short ? 1 : Int.random(in: 1...max(Int((o.room + 0.5) / st), 1))) * st }
            else if short { dist = min(140 * scale, o.room) }
            else { dist = CGFloat.random(in: min(140 * scale, o.room)...o.room) }
        }
        let dir = o.dir, c = o.clip, mirrored = o.mirrored
        let target = pos.x + dir * dist
        let look = pet.inserts[c.name].flatMap { Double.random(in: 0..<1) < 0.3 ? $0 : nil }
        whenReady(pet.chain(c) + (look.map { [$0] } ?? [])) { [weak self] in
            self?.settle(weak: true) { [weak self] in
                guard let self = self else { return }
                self.walkPendingUntil = -1
                guard self.mayStroll, self.restingForStroll, !self.dragging, !self.pressed, !self.frozen, !self.paused else { return }
                // 等解码的这一会儿别的猫先走起来了：这次让它，过几秒再试
                if (self.neighbors?() ?? []).contains(where: { $0 !== self && $0.isVisibleOnScreen && $0.walkActive }) { self.walkIn = 3; return }
                // 正播着“等你回复”的循环：先把它的收尾播完再起身
                self.leaveNow { [weak self] in
                    guard let self = self, self.mayStroll, !self.dragging, !self.pressed, !self.frozen, !self.paused else { return }
                    self.beginWalk(c, mirrored: mirrored, dir: dir, target: target, look: look != nil)
                }
            }
        }
        return true
    }

    // MARK: 走路不穿过别的猫
    //
    // 规则（都只看“前面”的猫，身后的不管；两只猫在同一个位置时按 id 排先后，保证各自往相反方向躲得开）：
    // 1. 挑落点：只走到前面那只猫跟前留出间距的地方。间距 = 两只猫落地点相隔至少 190 点 × 显示大小，
    //    并且两只猫不透明部分的外框之间至少留 20 点 × 显示大小（侧面走路的猫比坐着的宽得多，只看落地点不够）。
    //    前面那只正在走：把它从现在到落点的整段路都当成占着的。
    // 2. 走的途中每一拍重算一遍：前面的路被占了（别的猫被拖过来、别的猫开始做占地方的动作、两只对着走），
    //    就把落点缩到间距之前最近的整圈处，照常走完这一圈、播转身坐下。
    //    连这一圈走完都会碰到（外框相接）时，当场停下直接转身坐下，宁可姿势跳一下也不穿过去。
    // 3. 两只都在走、互相在对方前面：id 小的先走，它只把对方“走完当前这一圈”的那一小段当成占着的；
    //    id 大的让，把对方到落点的整段路都当成占着的。所以不会两只同时停、同时再走。
    //    一只追另一只：后面的看得见前面的，前面的不管身后，自然是后面的让。
    // 4. 拖动中的猫不受限制；放下后压着别的猫也不挪它。之后谁要走，前面有猫的方向余地不够就只会往另一边走。

    /// 从走路开始（含起步的转身、途中的回头看）到开始转身坐下之前
    private(set) var walkActive = false
    private var walkClipRef: Clip?
    private var walkReach: (l: CGFloat, r: CGFloat) = (0, 0)
    private var walkStep: CGFloat?            // 这一趟一圈走多远；nil = 随处可停
    private var walkIgnoresOthers = false     // 自测：这一趟不管别的猫（量内存、出图时让三只照旧同走）
    private(set) var userMoved = false        // 刚被拖过或被摆过位置（自测统计用，读一次清掉）
    static var counters: [String: [String: Int]] = [:]
    static func count(_ what: String, _ pet: String) { counters[what, default: [:]][pet, default: 0] += 1 }

    func takeUserMoved() -> Bool { let v = userMoved; userMoved = false; return v }

    /// 一个动作整段里，不透明部分从落地点往左、往右各伸出多远（点）
    private func reach(_ c: Clip, flip: Bool) -> (l: CGFloat, r: CGFloat) {
        let k = scale * c.relScale
        guard let m = c.metrics else {
            let l = c.anchor.x * k, r = (c.cell.width - c.anchor.x) * k
            return flip ? (r, l) : (l, r)
        }
        return flip ? (m.extR * k, m.extL * k) : (m.extL * k, m.extR * k)
    }

    /// 朝 dir 走一趟（转身、走路、回头看、转回来）整个过程的左右占地
    private func walkChainReach(_ c: Clip, mirrored: Bool) -> (l: CGFloat, r: CGFloat) {
        var out = reach(c, flip: mirrored)
        func add(_ x: (l: CGFloat, r: CGFloat)) { out = (max(out.l, x.l), max(out.r, x.r)) }
        if let l = pet.link(c, exit: false, flip: mirrored) { add(reach(l.clip, flip: l.flip)) }
        if let l = pet.link(c, exit: true, flip: mirrored) { add(reach(l.clip, flip: l.flip)) }
        if let lb = pet.inserts[c.name] { add(reach(lb, flip: mirrored)) }
        return out
    }

    /// 这只猫现在左右各占多宽。正面坐着时按所有正面坐姿动作里最宽的算（甩尾巴尖、舔毛随时会来，比待机宽一点）
    var bodyReach: (l: CGFloat, r: CGFloat) {
        if walkActive { return walkReach }
        guard let c = clip else { let h = pet.cell.width * scale / 2; return (h, h) }
        let now = reach(c, flip: flip)
        guard isSeated(c) else { return now }
        let s = seatReach
        return (max(now.l, s.l), max(now.r, s.r))
    }

    private func isSeated(_ c: Clip) -> Bool {
        guard let idle = pet.clips["idle"] else { return false }
        return c.facing == nil && c.cell == idle.cell && c.anchor == idle.anchor
    }

    /// 正面坐姿的动作（和待机同一种格子、不分朝向）里最宽的
    private var seatReach: (l: CGFloat, r: CGFloat) {
        var out: (l: CGFloat, r: CGFloat) = (0, 0)
        for c in pet.clips.values where c.metrics != nil && isSeated(c) {
            let x = reach(c, flip: false)
            out = (max(out.l, x.l), max(out.r, x.r))
        }
        return out
    }

    /// 这只猫不挑时候就会做的侧面动作最宽占多少：朝两边走（含转身、回头看）、“做完了”、“出错了”连同它们的衔接段。
    /// 闲时的大动作（打滚、伸懒腰）不算在里面：它们开始前自己看摆不摆得开（fitsHere）。
    private var stateReach: (l: CGFloat, r: CGFloat) {
        var out = seatReach
        func add(_ x: (l: CGFloat, r: CGFloat)) { out = (max(out.l, x.l), max(out.r, x.r)) }
        for d in [CGFloat(1), CGFloat(-1)] {
            if let (c, mirrored) = walkClip(dir: d) { add(walkChainReach(c, mirrored: mirrored)) }
        }
        for name in ["jumping", "failed"] {
            guard let c = pet.clips[name] else { continue }
            for x in pet.chain(c) { add(reach(x, flip: false)) }
        }
        return out
    }

    /// 走路只能停在整圈上（有转身收尾时）：一圈走多远。nil = 随处可停
    private func loopStep(_ c: Clip, mirrored: Bool) -> CGFloat? {
        guard pet.link(c, exit: true, flip: mirrored) != nil, c.total > 0 else { return nil }
        let st = speed(of: c) * CGFloat(c.total)
        return st > 1 ? st : nil
    }

    private func speed(of c: Clip) -> CGFloat {
        if let stride = c.stridePx, c.total > 0 { return stride * scale * c.relScale / CGFloat(c.total) }   // 平移距离跟着显示倍率走，脚才不打滑
        return 52 * scale
    }

    /// 走完当前这一圈会停在哪（落地点的横坐标）。还在起步转身：按走一圈算
    private var earliestStop: CGFloat {
        guard walkActive, let w = walkClipRef, walkStep != nil else { return pos.x }
        var left = w.total
        if activity == .walk, clip === w {
            left = w.durations[frame] - frameT
            for i in (frame + 1)..<max(w.count, frame + 1) { left += w.durations[i] }
        } else if let r = resumeAfter, r.0 === w {
            left = 0
            for i in r.1..<w.count { left += w.durations[i] }
        }
        return pos.x + walkDir * speed(of: w) * CGFloat(max(left, 0))
    }

    /// 这只猫占着的一段路（落地点的范围）。坐着、做原地动作、被拖着：就是它现在的位置。
    /// 正在走：full = 算到它的落点；否则只算到它走完当前这一圈的地方（问的人优先，它会让）。
    func claim(full: Bool) -> ClosedRange<CGFloat> {
        guard walkActive, !dragging else { return pos.x...pos.x }
        let stop = (full && !walkEnding) ? walkTarget : earliestStop
        return min(pos.x, stop)...max(pos.x, stop)
    }

    private func sharesGround(_ o: PetController) -> Bool {
        abs(o.pos.y - pos.y) < max(pet.cell.height * scale, o.pet.cell.height * o.scale)
    }

    /// 朝 dir 最远能把落地点走到哪：soft = 留足间距；hard = 两只猫的外框刚好相接。前面没有猫就是无穷远。
    /// choosing = 还没走、在挑落点（别的猫正在走的，一律算它整段路）。
    private func walkLimit(dir d: CGFloat, choosing: Bool, front: CGFloat? = nil) -> (soft: CGFloat, hard: CGFloat) {
        var soft = d * CGFloat.greatestFiniteMagnitude, hard = soft
        var mine = front
        if mine == nil {
            if walkActive { mine = d > 0 ? walkReach.r : walkReach.l }
            else if let (c, mirrored) = walkClip(dir: d) { let r = walkChainReach(c, mirrored: mirrored); mine = d > 0 ? r.r : r.l }
        }
        let myFront = mine ?? pet.cell.width * scale / 2
        for o in neighbors?() ?? [] where o !== self && o.isVisibleOnScreen && sharesGround(o) {
            let cl = o.claim(full: choosing || o.pet.id < pet.id)
            let near = d > 0 ? cl.lowerBound : cl.upperBound, far = d > 0 ? cl.upperBound : cl.lowerBound
            let ahead = (far - pos.x) * d
            if ahead < 0 { continue }
            if ahead == 0, (d > 0) != (o.pet.id > pet.id) { continue }     // 正好在同一个位置：按 id 排，各看一边
            let sp = spacing(to: o, dir: d, front: myFront, its: o.bodyReach)
            if (near - d * sp.need) * d < soft * d { soft = near - d * sp.need }
            if (near - d * sp.touch) * d < hard * d { hard = near - d * sp.touch }
        }
        return (soft, hard)
    }

    /// 我在它的 d 方向那一侧的对面、朝 d 走向它：两个落地点至少隔多远。touch = 外框刚好相接；need = 留足间距。
    /// its = 它现在左右占多宽。
    private func spacing(to o: PetController, dir d: CGFloat, front: CGFloat, its ob: (l: CGFloat, r: CGFloat)) -> (touch: CGFloat, need: CGFloat) {
        let touch = front + (d > 0 ? ob.l : ob.r)
        // 停下以后两只都还会原地转身、跳、趴下：按那时候最宽的样子也要摆得开
        let os = o.stateReach, ms = stateReach, mseat = seatReach
        let later = max((d > 0 ? ms.r : ms.l) + (d > 0 ? ob.l : ob.r), (d > 0 ? os.l : os.r) + (d > 0 ? mseat.r : mseat.l))
        return (touch, max(190 * scale, max(touch, later) + 20 * scale))
    }

    /// 自测统计用：我自己走过去、在坐着的它跟前停下，两个落地点最近会隔多远。比这还近只可能是被人摆的
    func approachNeed(_ o: PetController) -> CGFloat {
        let d: CGFloat = o.pos.x >= pos.x ? 1 : -1
        guard let (c, mirrored) = walkClip(dir: d) else { return 190 * scale }
        let r = walkChainReach(c, mirrored: mirrored)
        return spacing(to: o, dir: d, front: d > 0 ? r.r : r.l, its: o.seatReach).need
    }

    /// 自测统计用：正在原地做一个占地方的侧面动作（打滚、伸懒腰、跳、趴下），不是坐着也不是在走
    var inWideAction: Bool {
        guard !walkActive, !exiting, activity == .clip, let c = clip else { return false }
        return !isSeated(c) && enterMain == nil
    }

    /// 原地转身会不会碰到旁边正在做大动作的猫（它一会儿就做完，这次先不走；已经压在一起的不拦，让它走开）
    private func turnWouldHit(_ chain: (l: CGFloat, r: CGFloat)) -> Bool {
        guard let c = clip else { return false }
        let now = reach(c, flip: flip)
        for o in neighbors?() ?? [] where o !== self && o.isVisibleOnScreen && sharesGround(o) && o.inWideAction {
            let ob = o.bodyReach, dx = abs(o.pos.x - pos.x)
            let right = o.pos.x >= pos.x
            let cur = (right ? now.r + ob.l : now.l + ob.r), turned = (right ? chain.r + ob.l : chain.l + ob.r)
            if dx >= cur, dx < turned + 4 * scale { return true }
        }
        return false
    }

    /// 在原地做这个动作摆不摆得开（不碰到别的猫，也不挡正在走的猫的路）
    private func fitsHere(_ c: Clip) -> Bool {
        let me = reach(c, flip: false)
        for o in neighbors?() ?? [] where o !== self && o.isVisibleOnScreen && sharesGround(o) {
            let cl = o.claim(full: true), ob = o.bodyReach
            if cl.contains(pos.x) { return false }
            if cl.lowerBound > pos.x { if cl.lowerBound - pos.x < me.r + ob.l + 8 * scale { return false } }
            else if pos.x - cl.upperBound < me.l + ob.r + 8 * scale { return false }
        }
        return true
    }

    /// 走路的落点取“走整数圈”能到的地方（素材写了 stridePx、又有收尾动作时）：走到正好是一圈的末帧再接转身。
    /// 挑落点时先取整再看离别的猫够不够远，避让才算数。
    private func snapWalkTarget(_ target: CGFloat) -> CGFloat {
        let dir: CGFloat = target >= pos.x ? 1 : -1
        guard let (c, mirrored) = walkClip(dir: dir) else { return target }
        let k = scale * c.relScale
        guard let stride = c.stridePx, stride * k > 1, pet.link(c, exit: true, flip: mirrored) != nil else { return target }
        let loops = max((abs(target - pos.x) / (stride * k)).rounded(), 1)
        return pos.x + dir * loops * stride * k
    }

    /// force：自测用。1 = 不管落点合不合规矩照走（途中的规则照常生效）；2 = 这一趟完全不管别的猫。
    private func beginWalk(_ c: Clip, mirrored: Bool, dir: CGFloat, target: CGFloat, look: Bool, force: Int = 0) {
        var target = snapWalkTarget(target)
        let chainReach = walkChainReach(c, mirrored: mirrored)
        if force == 0 {
            if turnWouldHit(chainReach) { refuse("neighborBusy"); walkIn = min(walkIn, Double.random(in: 8...15)); return }
            // 等解码的这一会儿路可能被占了：能少走几圈就少走几圈，一圈都走不了这次就不走
            let lim = walkLimit(dir: dir, choosing: true, front: dir > 0 ? chainReach.r : chainReach.l).soft
            if (target - lim) * dir > 0.5 {
                let room = (lim - pos.x) * dir
                if let st = loopStep(c, mirrored: mirrored) {
                    let n = Int(((room + 0.5) / st).rounded(.down))
                    if n < 1 { refuse("blockedAtStart"); walkIn = min(walkIn, Double.random(in: 8...15)); return }
                    target = pos.x + dir * CGFloat(n) * st
                } else {
                    if room < 41 { refuse("blockedAtStart"); walkIn = min(walkIn, Double.random(in: 8...15)); return }
                    target = lim
                }
                PetController.count("shortenedAtStart", pet.id)
            }
        }
        walkTarget = target
        walkDir = dir
        walkClipRef = c
        walkReach = chainReach
        walkStep = loopStep(c, mirrored: mirrored)
        walkIgnoresOthers = force == 2
        lookArmed = look
        lookAfter = Double.random(in: 0.4...1.4)
        walkedFor = 0
        PetController.count("started", pet.id)
        if force == 0 {
            sinceWalk = 0
            PetController.walkLog.append((pet.id, PetController.simClock))
            if PetController.walkLog.count > 20000 { PetController.walkLog.removeFirst(10000) }
        }
        // 有转身段就先原地转过去，再从第 0 帧开始走
        begin(c, flip: mirrored) { [weak self] in
            self?.activity = .walk
            self?.start(c, loop: true, flip: mirrored)
            self?.walkActive = true
        }
        walkActive = true
    }

    /// 走路走到 atFrame 那一帧：停在原地把插播的那一行播一遍（跟走路同一个翻转方向，各按各的落地点对位），
    /// 播完从走路的 atFrame 接着走。
    private func lookBack(_ lb: Clip, walk: Clip) {
        lookArmed = false
        let fl = flip
        activity = .clip
        start(lb, loop: false, flip: fl, then: { [weak self] in
            guard let self = self else { return }
            self.activity = .walk
            self.start(walk, loop: true, flip: fl, from: lb.atFrame)
            self.walkActive = true
        })
        resumeAfter = (walk, lb.atFrame)
        walkActive = true
    }

    private func walkSpeed() -> CGFloat {
        guard let c = clip, c.total > 0 else { return 50 }
        return speed(of: c)
    }

    func update(dt: Double) {
        fadeTick(dt)
        housekeep(dt)
        step(dt)
        pump()
        trackHead(dt)
    }

    private func step(_ dt: Double) {
        if frozen { return }
        if dragging {
            advance(dt)
            return
        }
        switch activity {
        case .sit:
            idleTick(dt)
            if isFree && !paused && !pressed {
                sitLeft -= dt * PetController.tempo
                bigIn -= dt * PetController.tempo
                if sitLeft <= 0 { chooseNext() }
            } else if !isFree, !pressed, let name = replayName {
                replayIn -= dt
                if replayIn <= 0 { playState(name, every: replayRange) }
            }
            if activity == .sit, mayStroll, !paused, !pressed { walkTick(dt) }
        case .walk:
            if !mayStroll { strollDone(); return }
            if paused { leave { [weak self] in self?.strollDone() }; return }
            let speed = walkSpeed()
            let before = frame
            advance(dt)
            guard activity == .walk else { applyWindowOrigin(); return }     // 这一步里走完了，已经接上转身或坐下
            walkedFor += dt
            if lookArmed, !walkEnding, walkedFor >= lookAfter, let c = clip, let lb = pet.inserts[c.name],
               lb.ready, frame == lb.atFrame, before != frame {
                lookBack(lb, walk: c)
                applyWindowOrigin()
                return
            }
            if !walkIgnoresOthers, let c = clip {
                let lim = walkLimit(dir: walkDir, choosing: false)
                if pet.link(c, exit: true, flip: flip) != nil {
                    var left = c.durations[frame] - frameT
                    for i in (frame + 1)..<max(c.count, frame + 1) { left += c.durations[i] }
                    let loopEnd = pos.x + walkDir * speed * CGFloat(max(left, 0))
                    if (loopEnd - lim.hard) * walkDir > 0.5 {
                        // 连这一圈都走不完就会碰上（猫被拖到了眼前）：当场停，直接转身坐下
                        PetController.count("stoppedShort", pet.id)
                        leave { [weak self] in self?.strollDone() }
                        applyWindowOrigin()
                        return
                    }
                    if !walkEnding, (walkTarget - lim.soft) * walkDir > 0.5 {
                        let st = speed * CGFloat(c.total)
                        let n = max(((lim.soft - loopEnd) * walkDir / st + 0.002).rounded(.down), 0)
                        walkTarget = loopEnd + walkDir * n * st
                        PetController.count("yielded", pet.id)
                    }
                } else if (pos.x - lim.soft) * walkDir >= 0 {
                    PetController.count("yielded", pet.id)
                    strollDone()
                    applyWindowOrigin()
                    return
                } else if (walkTarget - lim.soft) * walkDir > 0 {
                    walkTarget = lim.soft
                }
            }
            pos.x += walkDir * speed * CGFloat(dt)
            if !walkEnding, let c = clip {
                if pet.link(c, exit: true, flip: flip) != nil {
                    // 有转身坐下要接：看这一圈走完会停在哪，离目标不到半圈了，就把这一圈走到末帧再接（首尾帧才对得上）
                    var left = c.durations[frame] - frameT
                    for i in (frame + 1)..<max(c.count, frame + 1) { left += c.durations[i] }
                    let loopEnd = pos.x + walkDir * speed * CGFloat(max(left, 0))
                    let half = speed * CGFloat(c.total) / 2
                    if (walkDir > 0 && loopEnd >= walkTarget - half) || (walkDir < 0 && loopEnd <= walkTarget + half) {
                        walkEnding = true
                        looping = false
                        onFinish = { [weak self] in self?.leave { [weak self] in self?.strollDone() } }
                    }
                } else if (walkDir > 0 && pos.x >= walkTarget) || (walkDir < 0 && pos.x <= walkTarget) {
                    pos.x = walkTarget
                    strollDone()
                }
            }
            if walkEnding {
                let vf = currentScreenFrame(), half = pet.cell.width * scale / 2
                pos.x = min(max(pos.x, vf.minX + half), vf.maxX - half)
            }
            applyWindowOrigin()
        case .clip:
            advance(dt)
            if activity == .clip, restingForStroll, !paused, !pressed { walkTick(dt) }
        }
    }

    // MARK: 自测（CATPETS_DEBUG=1 时用）

    func debugInfo() -> [String: Any] {
        let f = window.frame
        let b = bubble.frame
        return ["pet": pet.id, "x": Double(pos.x), "y": Double(pos.y), "due": nextDue, "shadowBusy": shadowBusy, "headBusy": headBusy, "bubbleAnimating": bubble.animating,
                "activity": "\(activity)", "clip": clip?.name ?? "", "frame": frame,
                "flip": flip, "looping": looping, "exiting": exiting, "backward": backward, "replayIn": replayName == nil ? -1 : replayIn, "walkDir": Double(walkDir),
                "window": [Double(f.minX), Double(f.minY), Double(f.width), Double(f.height)],
                "head": [Double(headPoint.x), Double(headPoint.y)],
                "frameTop": [Double(frameTop.x), Double(frameTop.y)],
                "bubbleEdge": "\(bubble.edge)", "bubbleAlpha": Double(bubble.shownAlpha),
                "level": window.level.rawValue, "ignoresMouse": window.ignoresMouseEvents,
                "drawnFeet": [Double(drawnFeet.x), Double(drawnFeet.y)], "originDrift": PetController.originDrift, "migrated": migratedPosition,
                "bubble": bubble.isVisible ? bubble.key : "", "bubbleText": bubble.debugText,
                "bubbleFrame": bubble.isVisible ? [Double(b.minX), Double(b.minY), Double(b.width), Double(b.height)] : [],
                "bubbleSettled": bubble.settled, "bubbleExpanded": bubble.expanded, "bubbleCrowded": bubble.crowded,
                "bubbleTail": Double(bubble.tailLength), "bubbleBuild": bubble.debugBuild,
                "bubbleTip": bubble.isVisible ? [Double(bubble.tailTip.x), Double(bubble.tailTip.y)] : [],
                "visible": window.isVisible, "session": session?.id ?? "",
                "retiring": retiring, "opacity": Double(shownOpacity),
                "relScale": Double(clip?.relScale ?? 1), "airborne": clip?.airborne ?? false,
                "ground": Double(ground), "lastWaitMs": debugLastWait,
                "shownClip": shownClip?.name ?? "", "shownFrame": shownFrame, "lookArmed": lookArmed, "canWalk": canWalk,
                "sitLeft": sitLeft, "bigIn": bigIn, "walkIn": walkIn, "sinceWalk": sinceWalk, "walkActive": walkActive, "walkTarget": Double(walkTarget),
                "walkEnding": walkEnding, "dragging": dragging, "settling": settleTo ?? -1, "finishing": finishing, "frames": clip?.count ?? 0,
                "reach": [Double(bodyReach.l), Double(bodyReach.r)], "stateReach": [Double(stateReach.l), Double(stateReach.r)],
                "advancing": activity == .walk ? Double(walkDir) : 0.0,
                "opaque": opaqueBox.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] } ?? [],
                "decodedFrames": decodedNow.frames, "decodedMB": Double(decodedNow.bytes) / 1048576,
                "cached": pet.sheets.filter { $0.loaded }.count, "sheets": pet.sheets.count]
    }

    var debugView: NSView { view }

    /// 自测：朝某个方向走起来。look = 这一趟要回头看一眼（素材有 look-back 才有效）
    func debugWalk(dir: CGFloat, dist: CGFloat = 160, look: Bool = false, force: Int = 1) {
        guard let (c, mirrored) = walkClip(dir: dir) else { return }
        frozen = false
        cancelTransitions()
        if activity != .sit { enterSit() }
        let lb = look ? pet.inserts[c.name] : nil
        let target = pos.x + dir * dist
        whenReady(pet.chain(c) + (lb.map { [$0] } ?? [])) { [weak self] in
            self?.beginWalk(c, mirrored: mirrored, dir: dir, target: target, look: lb != nil, force: force)
            self?.lookAfter = 0.3
        }
    }

    /// 自测：屏幕上这一帧不透明部分的外框，相对落地点，单位是 idle 行的 1x 像素（除掉了显示大小）。
    /// 从实际的图层位置算（容器的对齐、倍率、翻转 + 位图在容器里的位置），用来和直接从素材算的对比。
    var debugBox: [String: Any] {
        guard let c = shownClip, let d = shownDecoded, d.image != nil else { return ["pet": pet.id] }
        let r = box.convert(sprite.frame, to: view.layer)        // 窗口里的位置（点）
        let cx = winSize.width / 2
        return ["pet": pet.id, "clip": c.name, "frame": shownFrame, "flip": shownFlip,
                "left": Double((r.minX - cx) / scale), "right": Double((r.maxX - cx) / scale),
                "top": Double((r.maxY - ground) / scale), "bottom": Double((r.minY - ground) / scale)]
    }

    /// 自测：回到安静坐着（取消定格和正在播的动作）
    func debugSit() {
        frozen = false
        cancelTransitions()
        loadToken += 1
        enterSit()
    }

    /// 自测：把猫放到指定位置
    func debugPlace(_ p: CGPoint) {
        pos = p
        userMoved = true
        applyWindowOrigin()
    }

    /// 自测：照真的拖动那条路走一遍（begin 抓起、move 挪到某处、end 放下）
    func debugDrag(phase: String, to p: CGPoint?) {
        switch phase {
        case "begin":
            pressed = true
            dragging = true
            userMoved = true
            setDragClip(dir: 1)
        case "move":
            guard dragging, let p = p else { return }
            pos = p
            userMoved = true
            clampToScreen()
            applyWindowOrigin()
        default:
            guard dragging else { return }
            userMoved = true
            mouseUp(save: false)      // 自测不往设置里记位置（开发版和正式版共用一份设置）
        }
    }

    /// 自测：现在这一帧（按逻辑上播到的帧，不等画面）不透明部分在屏幕上的外框
    var opaqueBox: CGRect? {
        guard let c = clip, let m = c.metrics, frame < m.lefts.count else { return nil }
        let k = scale * c.relScale
        var x0 = (m.lefts[frame] - c.anchor.x) * k, x1 = (m.rights[frame] - c.anchor.x) * k
        if flip { (x0, x1) = (-x1, -x0) }
        let y0 = (c.anchor.y - m.bottoms[frame]) * k, y1 = (c.anchor.y - m.tops[frame]) * k
        return CGRect(x: pos.x + x0, y: pos.y + y0, width: x1 - x0, height: y1 - y0)
    }

    var debugActivity: String { "\(activity)" }

    /// 自测：定格在某个动作的某一帧（name 为空则恢复正常）
    func debugPose(clip name: String, frame f: Int, flip fl: Bool) {
        guard !name.isEmpty, let c = pet.clips[name] else { frozen = false; return }
        cancelTransitions()
        loadToken += 1
        pet.prepareNow([c], px: loadedPx)
        guard c.ready else { return }
        activity = name == "idle" ? .sit : .clip
        backward = false
        clip = c
        enterMain = nil
        resumeAfter = nil
        frame = min(max(f, 0), c.count - 1)
        flip = fl
        looping = c.play == .loop
        frozen = true
        pump()
        _ = c.sheet.store?.loadNow(c.cells[frame])
        render()
        snapHead()
        updateShadow(snap: true)
        CATransaction.flush()
    }

    /// 自测：照平时的路子播一个动作（后台解码，好了再播，带 enter / exit）
    func debugPlay(_ name: String) {
        guard let c = pet.clips[name] else { return }
        frozen = false
        cancelTransitions()
        if activity != .sit { enterSit() }
        let t0 = CACurrentMediaTime()
        whenReady(pet.chain(c)) { [weak self] in
            self?.debugLastWait = (CACurrentMediaTime() - t0) * 1000
            self?.playOnce(c)
        }
    }
    private(set) var debugLastWait: Double = 0

    var debugFrozen: Bool {
        get { frozen }
        set { frozen = newValue }
    }

    /// 把这只猫的窗口内容画成 PNG（应用自己画，不需要屏幕录制权限）
    func snapshotPNG() -> Data? {
        guard let layer = view.layer else { return nil }
        let s = winSize, k: CGFloat = 2
        guard let ctx = CGContext(data: nil, width: Int(s.width * k), height: Int(s.height * k),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: k, y: k)
        layer.render(in: ctx)
        guard let img = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
    }

    // MARK: 会话状态

    func setSession(_ s: Session?) {
        let old = shownState
        let changedSession = session !== s
        session = s
        let st = s?.state
        if !changedSession && st == old { return }
        if st == .done, pet.clips["jumping"] != nil { stateMark = (CACurrentMediaTime(), "jumping") }
        else if st == .failed, pet.clips["failed"] != nil { stateMark = (CACurrentMediaTime(), "failed") }
        else { stateMark = nil }
        shownState = st
        // 刚进入“等你回复”：走路的倒计时重新数，等够 150–300 秒再短走（否则干活期间数完的倒计时会让猫一等你就走开）
        if st == .waiting, old != .waiting || changedSession { walkIn = Double.random(in: 150...300) }
        if dragging { return }
        applyState(previous: old)
    }

    /// 播一个状态动作。按动作自己的 play 方式：loop 连续循环；hold 播一次停在最后一帧；
    /// once 播一次回到安静坐姿（呼吸、眨眼照常），给了 every 的话隔这么久随机再播一次。
    private func playState(_ name: String, every: ClosedRange<Double>? = nil) {
        replayName = nil
        guard let c = pet.clips[name] else { enterSit(); return }
        if c.play == .once, let r = every {
            replayName = name
            replayRange = r
            replayIn = c.total + Double.random(in: r)
        }
        // 没备好之前猫先照常待机；好了再开始（期间状态又变了，这次就作废）
        if !c.ready, activity != .sit { enterSit() }
        whenReady(pet.chain(c)) { [weak self] in self?.settle { [weak self] in
            guard let self = self, !self.dragging else { return }
            self.activity = .clip
            self.begin(c) { [weak self] in
                guard let self = self else { return }
                self.activity = .clip
                switch c.play {
                case .loop: self.start(c, loop: true)
                case .hold: self.start(c, loop: false, hold: true)
                case .once: self.start(c, loop: false, then: { [weak self] in self?.leave { [weak self] in self?.enterSit() } })
                }
            }
        } }
    }

    /// 会话状态变了。气泡那边立刻更新，不等这里（它由会话状态直接驱动）；猫不在半截上硬切：
    /// - 只播一次的动作（跳、打滚、舔毛、挥手、走路中回头看……）播到一半：等它播完，直接进那时最新的状态；
    /// - 正在播起步的那一段（转身、开始干活）：从现在这一帧倒放回坐姿，再进新状态；
    /// - 其余（循环的动作、停在最后一帧的“出错了”、走路）：先把 exit（如果有）播完，再做新状态的动作。
    /// 等的过程中状态又变了，只认最新的那个。
    private func applyState(previous: SessionState?) {
        replayName = nil
        if finishing { return }
        let enter = { [weak self] in if let s = self { s.enterState(previous: previous) } }
        guard activity == .clip, !exiting, !looping, !frozen, let c = clip else { leave(enter); return }
        if enterMain != nil, frame > 0 {
            loadToken += 1                        // 还在等解码的旧动作作废，不许它中途插进来
            exiting = true
            afterExit = enter
            start(c, loop: false, flip: flip, backward: true, from: frame, then: { [weak self] in
                guard let self = self else { return }
                self.exiting = false
                let f = self.afterExit
                self.afterExit = nil
                f?()
            })
            return
        }
        let resting = holdLast && frame == c.count - 1
        guard enterMain == nil, !resting, c.exit != Clip.reverseExit else { leave(enter); return }
        loadToken += 1
        finishing = true
        let resume = resumeAfter != nil ? onFinish : nil      // 走路中回头看：先接回走路，再照走路的规矩转身坐下
        onFinish = { [weak self] in
            self?.finishing = false
            resume?()
            self?.leave { [weak self] in self?.enterState(previous: nil) }
        }
    }

    /// 自测：每次换动作时，上一个动作停在哪一帧（查有没有在半截上硬切）
    static var cutLog: [[String: Any]]?
    private func logCut(to c: Clip, frame f: Int) {
        guard PetController.cutLog != nil, let o = clip else { return }
        PetController.cutLog?.append(["pet": pet.id, "from": o.name, "fromFrame": frame, "fromCount": o.count, "looping": looping,
                                      "backward": backward, "sit": activity == .sit, "to": c.name, "toFrame": f, "t": CACurrentMediaTime()])
    }

    /// 自测：把正在播的动作拨到第几帧
    func debugSeek(_ f: Int) {
        guard let c = clip else { return }
        frame = min(max(f, 0), c.count - 1)
        frameT = 0
        _ = c.sheet.store?.loadNow(c.cells[frame])
        render()
    }

    private func enterState(previous: SessionState?) {
        replayName = nil
        loadToken += 1                            // 还在等解码的旧动作作废
        guard let st = session?.state else {
            // 会话没了：不管正在播哪个状态动作（包括停在最后一帧的“出错了”），都放回去自己玩
            if activity == .clip { enterSit() }
            return
        }
        switch st {
        case .quiet, .finished, .background:
            if previous != nil && previous != .quiet && previous != .finished && previous != .background { enterSit() }
            else if activity == .clip { enterSit() }
        case .working:
            playState("running", every: 15...40)
        case .approval, .waiting:
            playState("waiting", every: 25...70)
        case .done:
            if pet.clips["jumping"] != nil { playState("jumping") } else { playState("waiting", every: 25...70) }
        case .failed:
            if pet.clips["failed"] != nil { playState("failed") } else { playState("waiting", every: 25...70) }
        }
    }

    // MARK: 鼠标

    func mouseDown() {
        PetController.kick?()
        pressed = true
        dragStartMouse = PetController.mouseNow
        dragStartPos = pos
        lastDragX = dragStartMouse.x
    }

    func mouseDragged() {
        guard pressed else { return }
        let m = PetController.mouseNow
        if !dragging {
            if hypot(m.x - dragStartMouse.x, m.y - dragStartMouse.y) < 4 { return }
            dragging = true
            setDragClip(dir: m.x >= dragStartMouse.x ? 1 : -1)
        }
        pos = CGPoint(x: dragStartPos.x + m.x - dragStartMouse.x, y: dragStartPos.y + m.y - dragStartMouse.y)
        userMoved = true
        clampToScreen()
        applyWindowOrigin()
        if abs(m.x - lastDragX) > 12 {
            let dir: CGFloat = m.x > lastDragX ? 1 : -1
            if dir != walkDir { setDragClip(dir: dir) }
            lastDragX = m.x
        }
    }

    private func setDragClip(dir: CGFloat) {
        walkDir = dir
        cancelTransitions()
        if let (c, mirrored) = walkClip(dir: dir) {
            whenReady([c]) { [weak self] in
                guard let self = self, self.dragging, self.walkDir == dir else { return }
                self.activity = .clip
                self.start(c, loop: true, flip: mirrored)
            }
        }
    }

    func rightMouseDown(_ event: NSEvent) { onRightClick?(self, event) }

    /// 兜底：按着的状态还在，但左键其实早松开了（松手事件没送到）。连续几拍都这样就当松手，免得窗口一直不穿透
    private var stuckTicks = 0
    func releaseIfStuck() {
        guard pressed, PetController.debugMouse == nil else { stuckTicks = 0; return }
        if NSEvent.pressedMouseButtons & 1 != 0 { stuckTicks = 0; return }
        stuckTicks += 1
        guard stuckTicks > 20 else { return }
        stuckTicks = 0
        if dragging { mouseUp() } else { pressed = false }
    }

    func mouseUp(save: Bool = true) {
        let wasDrag = dragging
        pressed = false
        dragging = false
        if wasDrag {
            // 拖到了像素密度不同的另一块屏幕：放下的这一刻就按新屏幕重备帧、重量头顶，位置一次落定（不等每秒一次的检查）
            if abs(wantPx - loadedPx) > 0.01 { reloadPixels() }
            if save { onMoved?(self) }
            cancelTransitions()
            if isFree { enterSit() } else { enterState(previous: nil) }      // 拖动是直接打断，不播 exit
        } else {
            onClick?(self)
        }
    }

    /// 没有会话时点一下：打个招呼
    func greet() {
        guard isFree, !exiting, activity == .sit, let c = pet.clips["waving"] else { return }
        whenReady(pet.chain(c)) { [weak self] in
            self?.settle(weak: true) { [weak self] in
                guard let self = self, self.isFree, self.activity == .sit, !self.dragging else { return }
                self.playOnce(c)
            }
        }
    }
}
