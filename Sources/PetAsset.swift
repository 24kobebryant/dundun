import AppKit

// pet.json（deskpets-1）的读取。未知字段一律忽略，所以素材那边可以自由加字段。

struct RowSpec: Decodable {
    let state: String
    let row: Int?            // 在图集里的起始行；帧数超过列数时自动折到后面的行
    let frames: Int
    let durations: [Double]? // 每帧毫秒；缺的按 120
    let anchor: [Double]?    // 落地点，单元格内 1x 像素，y 从上往下
    let stridePx: Double?    // 走路一个循环平移的距离（单元格 1x 像素），有它脚才不打滑
    let sheet: String?       // 这个动作单独一张图集（可选）
    let sheet2x: String?
    let columns: Int?
    let cell: [Int]?
    let scale: Double?       // 这个动作相对其他动作的显示倍率（可选）
    let play: String?        // once 播一次 / loop 连续循环 / hold 播一次停在最后一帧（可选）
    let facing: String?      // 侧面动作里猫原本朝哪边："left" / "right"；不写表示不分朝向（正面）
    let enter: String?       // 开始这个动作前先播的一段：另一行的 state 名
    let exit: String?        // 离开这个动作时先播的一段：另一行的 state 名，或 "reverse"（把本行倒放一遍）
    let transition: Bool?    // true = 这一行只是衔接用的，不当作闲时随机动作
    let during: String?      // 这一行插在哪个动作中间播（目前只支持插在走路行里）
    let atFrame: Int?        // 在那个动作的第几帧插进去，播完从这一帧接着走
    let sitHeight: Double?   // 这一行的画面里，这只猫坐着会有多高（格内 1x 像素）；各行按它统一成 idle 行的比例
}

struct BreathSpec: Decodable {
    let periodMs: Double?
    let scaleY: Double?
}

struct IdleSpec: Decodable {
    let restFrame: Int?
    let blinkFrames: [Int]?
    let blinkFrameMs: Double?
    let blinkEveryMs: [Double]?
    let breath: BreathSpec?
}

struct PetManifest: Decodable {
    let id: String
    let displayName: String?
    let spritesheetPath: String
    let spritesheet2xPath: String?
    let cell: [Int]
    let columns: Int
    let idle: IdleSpec?
    let rows: [RowSpec]
    let ambient: [String]?   // 闲着时随机播的动作；不写就用所有非保留动作
    let mirror: Bool?        // false 表示花纹左右不对称、不希望被水平翻转（缺省 true）
    let transitions: [String]? // 只做衔接用的行，不当作闲时随机动作
}

/// 一张图集文件。启动时只看文件头（尺寸）。像素从不整张解开：第一次用到时转成按帧随机读的缓存
/// （FrameCache，流式转换，内存里只有一排格子），播放时由 FrameStore 只解当前帧前后的一小段。
/// - 屏幕和显示大小用不到 2 倍图时（非 Retina 屏）只读 1 倍图；
/// - 用不到原图那么清晰时，缓存按实际需要的清晰度存（省内存也省磁盘）。
final class Sheet {
    let name: String
    let url1x: URL
    let url2x: URL?
    let unitW: Int           // 整张图的 1x 尺寸
    let unitH: Int
    let cell: (Int, Int)     // 一格的 1x 尺寸
    let quantum: Int         // 清晰度取 1/quantum 的整数倍，保证每格是整数个像素
    private let has1x: Bool
    private let srcF2x: CGFloat
    var maxRel: CGFloat = 1  // 用这张图的动作里最大的显示倍率
    var cacheDir = FrameCache.root
    /// 缓存开好了要通知谁（各个动作拿每帧的头顶、脚底数据）
    var listeners: [(FrameIndex) -> Void] = []
    private(set) var store: FrameStore?
    private var building = false
    private var buildPx: CGFloat = 0
    private var epoch = 0
    private var waiters: [() -> Void] = []

    init?(name: String, url1x: URL, url2x: URL?, columns: Int, cell: (Int, Int)) {
        func size(_ u: URL) -> (Int, Int)? {
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
                  let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
            return (w, h)
        }
        let s2 = url2x.flatMap { FileManager.default.fileExists(atPath: $0.path) ? size($0) : nil }
        let s1 = size(url1x)
        let w = columns * cell.0
        guard w > 0, cell.1 > 0 else { return nil }
        var h = 0
        if let s = s1 { h = Int((Double(s.1) * Double(w) / Double(s.0)).rounded()) }
        else if let s = s2 { h = Int((Double(s.1) * Double(w) / Double(s.0)).rounded()) }
        guard h > 0 else { return nil }
        self.name = name
        self.url1x = url1x
        self.url2x = s2 != nil ? url2x : nil
        has1x = s1 != nil
        srcF2x = s2.map { CGFloat($0.0) / CGFloat(w) } ?? 1
        unitW = w
        unitH = h
        self.cell = cell
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        quantum = max(gcd(cell.0, cell.1), 1)
    }

    var loaded: Bool { store != nil }

    /// 这个清晰度要读哪个文件、缓存存成多清晰
    private func plan(px: CGFloat) -> (src: URL, f: CGFloat) {
        let need = px * maxRel
        let use2x = url2x != nil && (need > 1.01 || !has1x)
        let srcF: CGFloat = use2x ? srcF2x : 1
        let q = CGFloat(quantum)
        var f = min(srcF, max((need * q - 0.0001).rounded(.up) / q, min(1, srcF)))
        if f > srcF * 0.93 { f = srcF }          // 差不多就按原图存，不白缩一遍
        return (use2x ? url2x! : url1x, f)
    }

    private func urls(_ f: CGFloat) -> (URL, URL) {
        let base = "\(name)@\(Int((f * 1000).rounded()))"
        return (cacheDir.appendingPathComponent(base + ".idx"), cacheDir.appendingPathComponent(base + ".dat"))
    }

    private func adopt(_ idx: FrameIndex, dat: URL) {
        guard let s = FrameStore(index: idx, dat: dat, name: name) else { return }
        store = s
        listeners.forEach { $0(idx) }
    }

    /// 缓存已经有了就开（很快，只读一个小索引）；没有返回 false
    @discardableResult func openIfCached(px: CGFloat) -> Bool {
        if store != nil { return true }
        let p = plan(px: px), u = urls(p.f)
        guard let idx = FrameCache.open(src: p.src, f: p.f, idxURL: u.0, datURL: u.1) else { return false }
        adopt(idx, dat: u.1)
        return store != nil
    }

    /// 主线程上当场转（只给待机动作和自测定格用）
    func ensureNow(px: CGFloat) {
        if openIfCached(px: px) { return }
        let p = plan(px: px), u = urls(p.f)
        if let idx = FrameCache.build(src: p.src, f: p.f, unitSheet: (unitW, unitH), unitCell: cell, idxURL: u.0, datURL: u.1) { adopt(idx, dat: u.1) }
    }

    /// 没有缓存就在后台转，好了在主线程回调。urgent = 马上要播，不排在后台批量转换后面。
    func ensure(px: CGFloat, urgent: Bool, done: @escaping () -> Void) {
        if openIfCached(px: px) { done(); return }
        waiters.append(done)
        if building { return }
        building = true
        buildPx = px
        let p = plan(px: px), u = urls(p.f), e = epoch
        let sheetSize = (unitW, unitH), cell = self.cell
        (urgent ? FrameCache.urgent : FrameCache.background).async {
            let idx = FrameCache.build(src: p.src, f: p.f, unitSheet: sheetSize, unitCell: cell, idxURL: u.0, datURL: u.1)
            DispatchQueue.main.async {
                self.building = false
                if e == self.epoch, let idx = idx, self.store == nil { self.adopt(idx, dat: u.1) }
                let w = self.waiters
                self.waiters = []
                w.forEach { $0() }
            }
        }
    }

    /// 清晰度变了：放掉现在的，下次按新的清晰度开
    func reset() {
        epoch += 1
        store = nil
    }
}

enum PlayMode: String {
    case once, loop, hold
    /// 没写 play 时：走路连续循环，出错停在最后一帧，其余播一次
    static func fallback(for state: String) -> PlayMode {
        switch state {
        case "running-right", "running-left": return .loop
        case "failed": return .hold
        default: return .once
        }
    }
}

/// 从透明度表量出来的每帧数据（量一次就留着，很小）
struct ClipMetrics {
    var tops: [CGFloat] = []      // 每帧不透明区域的顶边（单元格内，y 从上往下）
    var bottoms: [CGFloat] = []   // 每帧不透明区域的底边
    var footSpans: [(CGFloat, CGFloat)] = []  // 每帧贴地那一小段（底部约 8% 高度）不透明像素的左右范围
    var headXs: [CGFloat] = []    // 每帧头部（最上面 25% 高度）的水平中心
    var topMin: CGFloat = 0       // 整个动作里猫头最高到哪
    var lefts: [CGFloat] = []     // 每帧不透明区域的左边、右边（单元格内）
    var rights: [CGFloat] = []
    var extL: CGFloat = 0         // 整个动作里不透明部分往落地点左边、右边最多伸出多远
    var extR: CGFloat = 0
    var quiet: [Double] = []      // 连续循环的行：每帧的轮廓和第 0 帧差多少（0 = 一样，1 = 完全不重合）；别的行是空的
    var airborne = false          // 动作里有离地的帧（跳跃）
}

final class Clip {
    let name: String
    let play: PlayMode
    let explicitLoop: Bool   // pet.json 里明确写了 play: "loop"
    let origins: [CGPoint]   // 每帧在图集里的左上角（1x 像素）
    let durations: [Double]  // 秒
    let anchor: CGPoint      // 单元格内，y 从上往下
    let cell: CGSize
    let stridePx: CGFloat?
    let relScale: CGFloat    // 显示倍率：idle.sitHeight / 本行.sitHeight；有一边没写 sitHeight 才用本行的 scale
    let sheet: Sheet
    let total: Double
    var count: Int { origins.count }
    var metrics: ClipMetrics?
    /// 缓存开好了、每帧数据也有了，可以播（具体哪几帧解成了位图由 FrameStore 管）
    var ready: Bool { sheet.loaded && metrics != nil }
    let cells: [Int]         // 每帧是图集里的第几格
    var during: String?      // 这一行是插在哪个动作中间播的（look-back 插在走路里）
    var atFrame = 0          // 在那个动作的第几帧插进去、播完接回第几帧
    var tops: [CGFloat] { metrics?.tops ?? [] }
    var bottoms: [CGFloat] { metrics?.bottoms ?? [] }
    var footSpans: [(CGFloat, CGFloat)] { metrics?.footSpans ?? [] }
    var headXs: [CGFloat] { metrics?.headXs ?? [] }
    var topMin: CGFloat { metrics?.topMin ?? 0 }
    var airborne: Bool { metrics?.airborne ?? false }
    var facing: String?      // 素材原始朝向，只记录；带朝向的闲时动作按原样播，不翻转
    var enter: String?       // 开始前先播哪一行
    var exit: String?        // 离开时先播哪一行，或 "reverse"
    var enterIsDefault = false   // enter 不是 pet.json 里写的，是走路行默认接的转身：要看朝向对不对得上
    var exitIsDefault = false
    static let reverseExit = "reverse"

    init(name: String, play: PlayMode, explicitLoop: Bool, origins: [CGPoint], durations: [Double], anchor: CGPoint,
         cell: CGSize, stridePx: CGFloat?, relScale: CGFloat, sheet: Sheet) {
        self.name = name
        self.play = play
        self.explicitLoop = explicitLoop
        self.origins = origins
        self.durations = durations
        self.anchor = anchor
        self.cell = cell
        self.stridePx = stridePx
        self.relScale = relScale
        self.sheet = sheet
        self.total = durations.reduce(0, +)
        let cols = max(sheet.unitW / max(Int(cell.width), 1), 1)
        cells = origins.map { Int($0.y) / max(Int(cell.height), 1) * cols + Int($0.x) / max(Int(cell.width), 1) }
        sheet.listeners.append { [weak self] idx in self?.adopt(idx) }
    }

    /// 缓存里量好的每帧数据
    private func adopt(_ idx: FrameIndex) {
        var m = ClipMetrics()
        for i in cells {
            guard i < idx.count, idx.mw[i] > 0 else {
                m.tops.append(cell.height); m.bottoms.append(cell.height); m.footSpans.append((anchor.x - 20, anchor.x + 20)); m.headXs.append(anchor.x)
                m.lefts.append(anchor.x); m.rights.append(anchor.x)
                continue
            }
            m.lefts.append(CGFloat(idx.mx[i])); m.rights.append(CGFloat(idx.mx[i] + idx.mw[i]))
            m.tops.append(CGFloat(idx.top[i]))
            m.bottoms.append(CGFloat(idx.bottom[i]))
            m.footSpans.append(idx.footLo[i] >= 0 ? (CGFloat(idx.footLo[i]), CGFloat(idx.footHi[i])) : (anchor.x - 20, anchor.x + 20))
            m.headXs.append(idx.headX[i] >= 0 ? CGFloat(idx.headX[i]) : anchor.x)
        }
        m.topMin = m.tops.min() ?? 0
        m.airborne = m.bottoms.contains { anchor.y - $0 > cell.height * 0.08 }
        m.extL = max(anchor.x - (m.lefts.min() ?? anchor.x), 0)
        m.extR = max((m.rights.max() ?? anchor.x) - anchor.x, 0)
        if play == .loop, name != "running-left", name != "running-right", count > 1 { m.quiet = quietDiffs(idx) }
        metrics = m
    }

    /// 每帧的轮廓和第 0 帧差多少：两帧不透明区域“只有一边有”的面积 ÷ “至少一边有”的面积，按 1x 透明度表算。
    /// 离开循环动作时用它挑“安静帧”。透明度表就在缓存文件里，一行几十帧读一遍不到几毫秒，所以每次开缓存时现算，
    /// 不另存一份（缓存按源图失效，现算的不会和素材对不上）。
    private func quietDiffs(_ idx: FrameIndex) -> [Double] {
        guard let st = sheet.store else { return [] }
        let w = Int(cell.width), h = Int(cell.height)
        func grid(_ i: Int) -> [UInt8] {
            var g = [UInt8](repeating: 0, count: w * h)
            guard i < idx.count, let bits = st.maskBits(i) else { return g }
            let mx = idx.mx[i], my = idx.my[i], mw = idx.mw[i], mh = idx.mh[i]
            for y in 0..<mh where my + y < h {
                for x in 0..<mw where mx + x < w {
                    let k = y * mw + x
                    if bits[k >> 3] & (1 << UInt8(k & 7)) != 0 { g[(my + y) * w + mx + x] = 1 }
                }
            }
            return g
        }
        let base = grid(cells[0])
        var out: [Double] = [0]
        for f in 1..<cells.count {
            let g = grid(cells[f])
            var x = 0, u = 0
            for k in 0..<(w * h) { x += Int(g[k] ^ base[k]); u += Int(g[k] | base[k]) }
            out.append(u > 0 ? Double(x) / Double(u) : 0)
        }
        return out
    }

    /// 离开循环动作最多等多久
    static let settleMax = 1.0
    /// 差异只差这么一点的两帧算一样安静，取先到的
    static let quietTie = 0.004

    /// 现在播到第 frame 帧（这一帧已经显示了 frameT 秒），要离开这个循环：该等到哪一帧开始的那一刻再接下一个动作。
    /// 候选是现在这一帧（不等）和 settleMax 秒内会播到的每一帧；取轮廓和第 0 帧差得最少的，差不多的取先到的。
    /// 第 0 帧自己差异是 0，所以 1 秒内能回到第 0 帧就等到第 0 帧。
    func quietPlan(frame: Int, frameT: Double) -> (frame: Int, wait: Double, diff: Double) {
        guard let q = metrics?.quiet, q.count == count, count > 1, frame >= 0, frame < count else { return (frame, 0, 0) }
        var best = (frame: frame, wait: 0.0, diff: q[frame])
        var t = max(durations[frame] - frameT, 0)
        var f = frame
        for _ in 0..<count {
            f = (f + 1) % count
            if t > Clip.settleMax { break }
            if q[f] < best.diff - Clip.quietTie { best = (f, t, q[f]) }
            if f == 0 { break }
            t += durations[f]
        }
        return best
    }

    /// 这一帧现在解好了没有（没有就是 nil，由调用方先留着上一帧）
    func decoded(_ frame: Int) -> DecodedFrame? {
        guard frame >= 0, frame < cells.count else { return nil }
        return sheet.store?.frames[cells[frame]]
    }

    /// 开头 n 帧是哪几格
    func head(_ n: Int) -> [Int] { Array(cells.prefix(n)) }

}

final class Pet {
    /// 配给会话状态和走路用的动作，不拿来闲着时随机播。review（看一看）不在里面：等你批准时播的是 waiting，它就当一个闲时的小动作
    static let reserved: Set<String> = ["idle", "running-right", "running-left", "waving", "jumping",
                                        "failed", "waiting", "running"]
    let id: String
    let displayName: String
    let cell: CGSize
    let idle: IdleSpec?
    let clips: [String: Clip]
    let ambient: [String]
    let sheets: [Sheet]
    let mirror: Bool         // false = 花纹左右不对称，不希望被水平翻转
    /// 插在别的动作中间播的行：被插的动作名 → 插播的那一行（look-back 插在 running-left 里）
    let inserts: [String: Clip]
    /// 制作工具说没做成的动作（pet.json 的 missing）。只给主人看，不影响播放
    let missing: [ActionLack]
    /// 所有动作按各自倍率摆在落地点上时，往左右、往上、往下最多伸出多远（1x 像素）。窗口按它定大小，哪个动作都不裁。
    let reachX: CGFloat
    let reachUp: CGFloat
    let reachDown: CGFloat

    init(id: String, displayName: String, cell: CGSize, idle: IdleSpec?, clips: [String: Clip], ambient: [String], sheets: [Sheet], mirror: Bool = true, missing: [ActionLack] = []) {
        self.missing = missing
        self.mirror = mirror
        self.id = id
        self.displayName = displayName
        self.cell = cell
        self.idle = idle
        self.clips = clips
        self.ambient = ambient
        self.sheets = sheets
        var ins: [String: Clip] = [:]
        for c in clips.values.sorted(by: { $0.name < $1.name }) {
            if let d = c.during, let host = clips[d], c.atFrame >= 0, c.atFrame < host.count, ins[d] == nil { ins[d] = c }
        }
        inserts = ins
        var rx: CGFloat = 0, up: CGFloat = 0, down: CGFloat = 0
        for c in clips.values {
            rx = max(rx, max(c.anchor.x, c.cell.width - c.anchor.x) * c.relScale)     // 翻转后左右对调，所以取大的一边
            up = max(up, c.anchor.y * c.relScale)
            down = max(down, (c.cell.height - c.anchor.y) * c.relScale)
        }
        reachX = rx; reachUp = up; reachDown = down
    }

    /// c（按 flip 翻转着播）的 enter 或 exit 段用哪一行、要不要翻转；nil = 不接。
    /// pet.json 里明确写的：照用，跟主动作同一个翻转方向。
    /// 走路行默认接的转身（turn-to-side / turn-to-sit）要看朝向：转身行的 facing 和这次走路实际朝向一致才用；
    /// 相反时，只有允许翻转（顶层 mirror 不是 false）并且这次走路本身就是翻转素材，才把转身翻过来用；否则不接。
    func link(_ c: Clip, exit: Bool, flip: Bool) -> (clip: Clip, flip: Bool)? {
        guard let name = exit ? c.exit : c.enter, name != Clip.reverseExit, let seg = clips[name] else { return nil }
        guard exit ? c.exitIsDefault : c.enterIsDefault, let segFacing = seg.facing else { return (seg, flip) }
        let walkRight = (c.name == "running-right") != flip
        let needFlip = (segFacing == "right") != walkRight
        if !needFlip { return (seg, false) }
        return (mirror && flip) ? (seg, true) : nil
    }

    /// 一个动作连同它的 enter / exit 段
    func chain(_ c: Clip) -> [Clip] {
        var out = [c]
        if let e = c.enter, let x = clips[e] { out.append(x) }
        if let e = c.exit, e != Clip.reverseExit, let x = clips[e] { out.append(x) }
        return out
    }

    /// 这些动作的缓存都开好了再回调（主线程）。已经好了就立刻回调。
    func prepare(_ list: [Clip], px: CGFloat, done: @escaping () -> Void) {
        var todo: [Sheet] = []
        for c in list where !c.ready && !todo.contains(where: { $0 === c.sheet }) { todo.append(c.sheet) }
        if todo.isEmpty { done(); return }
        var left = todo.count
        for s in todo {
            s.ensure(px: px, urgent: true) {
                left -= 1
                if left == 0 { done() }
            }
        }
    }

    func prepareNow(_ list: [Clip], px: CGFloat) {
        for c in list where !c.ready { c.sheet.ensureNow(px: px) }
    }

    /// 现成的缓存全部开好（只读索引，很快）；没有的在后台一张一张转，先转状态一到就要播的。
    private var prebuildToken = 0
    func warmUp(px: CGFloat) {
        prebuildToken += 1
        let t = prebuildToken
        for s in sheets { s.openIfCached(px: px) }
        let first = ["idle", "jumping", "failed", "waiting", "running", "running-left", "running-right",
                     "turn-to-side", "turn-to-sit", "turn-to-side-right", "turn-to-sit-right", "waving", "review"]
        var order: [Sheet] = []
        for c in first.compactMap({ clips[$0] }) + clips.values.sorted(by: { $0.total < $1.total }) where !c.sheet.loaded {
            if !order.contains(where: { $0 === c.sheet }) { order.append(c.sheet) }
        }
        func next(_ i: Int) {
            guard t == prebuildToken, i < order.count else { return }
            order[i].ensure(px: px, urgent: false) { next(i + 1) }
        }
        next(0)
    }

    /// 显示大小或屏幕像素密度变了：全部按新的清晰度重来
    func resetCaches() {
        prebuildToken += 1
        for s in sheets { s.reset() }
    }

    static func load(dir: URL) -> Pet? {
        let manifestURL = dir.appendingPathComponent("pet.json")
        guard let data = try? Data(contentsOf: manifestURL) else { return nil }
        let m: PetManifest
        do { m = try JSONDecoder().decode(PetManifest.self, from: data) }
        catch { NSLog("CatPets: %@ 的 pet.json 读不了：%@", dir.lastPathComponent, "\(error)"); return nil }
        guard m.cell.count == 2, m.columns > 0 else { return nil }

        let cacheDir = FrameCache.root.appendingPathComponent("\(m.id)-\(FrameCache.fnv(dir.standardizedFileURL.path))", isDirectory: true)
        var sheets: [String: Sheet] = [:]
        var order: [Sheet] = []
        func sheet(_ p1: String, _ p2: String?, columns: Int, cell: (Int, Int)) -> Sheet? {
            if let s = sheets[p1] { return s }
            let s = Sheet(name: p1, url1x: dir.appendingPathComponent(p1),
                          url2x: p2.map { dir.appendingPathComponent($0) }, columns: columns, cell: cell)
            if let s = s { s.cacheDir = cacheDir; sheets[p1] = s; order.append(s) }
            return s
        }

        // 各行按 sitHeight 统一比例：以 idle 行为基准，倍率 = idle.sitHeight / 本行.sitHeight。
        // 制作工具会把同一个比值再写进 scale，两个都写了就只算一次；没写 sitHeight 的行才用 scale，都没写是 1
        let baseSit = m.rows.first { $0.state == "idle" }?.sitHeight
        var clips: [String: Clip] = [:]
        for r in m.rows where r.frames > 0 {
            let cellArr = (r.cell?.count == 2) ? r.cell! : m.cell
            let cols = r.columns ?? m.columns
            let cw = cellArr[0], ch = cellArr[1]
            let s: Sheet?
            if let own = r.sheet { s = sheet(own, r.sheet2x, columns: cols, cell: (cw, ch)) }
            else { s = sheet(m.spritesheetPath, m.spritesheet2xPath, columns: cols, cell: (cw, ch)) }
            guard let sh = s, cols > 0 else { continue }
            var origins: [CGPoint] = []
            let startRow = r.row ?? 0
            for i in 0..<r.frames {
                let o = CGPoint(x: (i % cols) * cw, y: (startRow + i / cols) * ch)
                if Int(o.x) + cw > sh.unitW || Int(o.y) + ch > sh.unitH { break }
                origins.append(o)
            }
            if origins.isEmpty { continue }
            var durs: [Double] = []
            for i in 0..<origins.count {
                let ms = (r.durations != nil && i < r.durations!.count) ? r.durations![i] : 120
                durs.append(max(ms, 16) / 1000)
            }
            let anchor: CGPoint
            if let a = r.anchor, a.count == 2 { anchor = CGPoint(x: a[0], y: a[1]) }
            else { anchor = CGPoint(x: CGFloat(cw) / 2, y: CGFloat(ch) - 6) }
            var rel = CGFloat(r.scale ?? 1)
            if let b = baseSit, let h = r.sitHeight, b > 0, h > 0 { rel = CGFloat(b / h) }
            sh.maxRel = clips.values.contains { $0.sheet === sh } ? max(sh.maxRel, rel) : rel
            clips[r.state] = Clip(name: r.state,
                                  play: r.play.flatMap { PlayMode(rawValue: $0) } ?? PlayMode.fallback(for: r.state),
                                  explicitLoop: r.play == "loop",
                                  origins: origins, durations: durs,
                                  anchor: anchor, cell: CGSize(width: cw, height: ch),
                                  stridePx: r.stridePx.map { CGFloat($0) },
                                  relScale: rel, sheet: sh)
        }
        for r in m.rows { if let f = r.facing, f == "left" || f == "right" { clips[r.state]?.facing = f } }
        for r in m.rows { if let d = r.during, d != r.state { clips[r.state]?.during = d; clips[r.state]?.atFrame = r.atFrame ?? 0 } }
        // 衔接：行里写了 enter / exit 的按写的来（指向不存在的行就当没写）；
        // 没写时，素材里有 turn-to-side / turn-to-sit 的话，走路默认先转身再走、走完转回来坐下。
        var linking = Set(m.transitions ?? [])
        for r in m.rows {
            guard let c = clips[r.state] else { continue }
            let walking = r.state == "running-right" || r.state == "running-left"
            let enter = r.enter ?? (walking ? "turn-to-side" : nil)
            let exit = r.exit ?? (walking ? "turn-to-sit" : nil)
            if let e = enter, e != r.state, clips[e] != nil { c.enter = e; c.enterIsDefault = r.enter == nil; linking.insert(e) }
            if let x = exit {
                if x == Clip.reverseExit { c.exit = x }
                else if x != r.state, clips[x] != nil { c.exit = x; c.exitIsDefault = r.exit == nil; linking.insert(x) }
            }
            if r.transition == true || r.during != nil { linking.insert(r.state) }
        }
        // 走路：行名就是素材里猫实际面朝的方向。两行都有时各用各的；只有一行时另一个方向用它水平翻转。
        if m.mirror == false, (clips["running-right"] == nil) != (clips["running-left"] == nil) {
            NSLog("CatPets: %@ 缺少另一方向的走路素材，暂用翻转", m.id)
        }
        guard clips["idle"] != nil else {
            NSLog("CatPets: %@ 没有 idle 动作，跳过", dir.lastPathComponent)
            return nil
        }
        var ambient = m.ambient ?? clips.keys.filter { !Pet.reserved.contains($0) }.sorted()
        ambient = ambient.filter { clips[$0] != nil && !linking.contains($0) }
        return Pet(id: m.id, displayName: m.displayName ?? m.id,
                   cell: CGSize(width: m.cell[0], height: m.cell[1]),
                   idle: m.idle, clips: clips, ambient: ambient, sheets: order, mirror: m.mirror ?? true,
                   missing: Lacks.parse(((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["missing"]))
    }

    /// 这只猫所有图片的指纹（文件大小 + 头尾内容）
    static func contentKey(dir: URL) -> String {
        let exts: Set<String> = ["png", "webp", "jpg", "jpeg", "gif"]
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var parts: [String] = []
        for f in files {
            // 只读文件大小和头尾各 64KB：素材可能上百 MB，启动时不整个读进来
            guard let fh = try? FileHandle(forReadingFrom: f) else { continue }
            defer { try? fh.close() }
            let size = (try? fh.seekToEnd()) ?? 0
            try? fh.seek(toOffset: 0)
            var d = fh.readData(ofLength: 65536)
            if size > 131072 { try? fh.seek(toOffset: size - 65536); d.append(fh.readData(ofLength: 65536)) }
            var h: UInt64 = 1469598103934665603          // FNV-1a
            d.withUnsafeBytes { buf in
                for b in buf { h = (h ^ UInt64(b)) &* 1099511628211 }
            }
            parts.append("\(size):\(h)")
        }
        return parts.joined(separator: ",")
    }

    static func loadAll(from root: URL) -> [Pet] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var pets: [Pet] = []
        var seen = Set<String>()
        var seenLooks = Set<String>()
        for d in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: d.path, isDirectory: &isDir), isDir.boolValue else { continue }
            // 同一只猫只出现一次：id 相同，或者图片内容完全一样（同一份素材被复制了一遍）都算重复
            guard let p = Pet.load(dir: d), !seen.contains(p.id) else { continue }
            let look = Pet.contentKey(dir: d)
            if !look.isEmpty, seenLooks.contains(look) {
                NSLog("CatPets: %@ 和前面的猫素材完全一样，跳过", d.lastPathComponent)
                continue
            }
            seen.insert(p.id)
            if !look.isEmpty { seenLooks.insert(look) }
            pets.append(p)
        }
        return pets
    }
}
