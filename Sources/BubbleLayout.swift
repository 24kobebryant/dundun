import AppKit

/// 几只猫靠得近时气泡怎么让。规矩：
/// 1. 每个气泡的尾巴尖永远在自己的猫头上。让位只左右挪（尾巴沿底边滑），不往别的气泡头上叠。
/// 2. 左右挪不开：只留最要紧的那个展开，其余收成小胶囊；小胶囊之间再左右错开。
///    要紧程度：正在打字 > 鼠标停在这只猫或它的气泡上 > 需要你 > 出错 > 已完成 > 运行中，同档看谁最近有动静。
/// 3. 收成胶囊还是让不开（三只猫几乎贴在一起、中间那只展开着）：展开的那个原地抬高，尾巴拉长成楔形，
///    仍然直直指着自己的猫，小胶囊留在各自的猫头上。
/// 4. 尾巴最长 48 点。要抬得更高才让得开（旁边的猫站得高）就不抬了：展开的气泡盖在旁边的胶囊上，
///    被盖住的胶囊淡出；其中同样在等你的有几个，写在展开的气泡上，处理完这个自动轮到下一个。
final class BubbleLayout {
    static let gap: CGFloat = 6
    /// 被挤成胶囊的气泡，要多空出这么多才重新展开，免得猫走动时在临界位置来回跳
    static let regrow: CGFloat = 12

    struct Item {
        var rect: NSRect
        var tipX: CGFloat
        var range: ClosedRange<CGFloat>
        var prio: Int                 // 0 最要紧
        var pad: CGFloat = 0
        var x: CGFloat = 0            // 解出来的左边缘
    }

    private var wasCrowded = Set<ObjectIdentifier>()
    private var orderKey = ""

    private static func rows(_ a: NSRect, _ b: NSRect) -> Bool {
        a.minY < b.maxY + gap - 0.01 && b.minY < a.maxY + gap - 0.01
    }

    /// 只左右挪，能不能让所有气泡互不遮挡。能：每个 item 的 x 是最终位置（要紧的尽量不动），返回空。
    /// 不能：x 是尽力错开后的位置，返回卡住的那一组的下标。
    static func solve(_ items: inout [Item]) -> [Int] {
        let n = items.count
        guard n > 0 else { return [] }
        // 按尾巴尖从左到右排，气泡保持这个顺序（尾巴不交叉）
        let order = (0..<n).sorted { items[$0].tipX != items[$1].tipX ? items[$0].tipX < items[$1].tipX : items[$0].prio < items[$1].prio }
        var lo = items.map { $0.rect.minX + $0.range.lowerBound }
        var hi = items.map { $0.rect.minX + $0.range.upperBound }
        func g(_ i: Int, _ j: Int) -> CGFloat { gap + max(items[i].pad, items[j].pad) }
        func linked(_ i: Int, _ j: Int) -> Bool { rows(items[i].rect, items[j].rect) }

        // 每个气泡最靠左、最靠右能到哪（考虑两边的邻居）
        func bounds() -> (L: [CGFloat], R: [CGFloat], stuck: Int?) {
            var L = lo, R = hi
            var stuck: Int? = nil
            for (a, i) in order.enumerated() {
                for j in order[..<a] where linked(i, j) { L[i] = max(L[i], L[j] + items[j].rect.width + g(i, j)) }
                if L[i] > hi[i] + 0.5 { if stuck == nil { stuck = i }; L[i] = hi[i] }
            }
            for (a, i) in order.enumerated().reversed() {
                for j in order[(a + 1)...] where linked(i, j) { R[i] = min(R[i], R[j] - items[i].rect.width - g(i, j)) }
                if R[i] < L[i] { R[i] = L[i] }
            }
            return (L, R, stuck)
        }

        let first = bounds()
        // 按要紧程度依次定位置：越要紧越靠近自己的理想位置，定下来就不再动
        for i in (0..<n).sorted(by: { items[$0].prio < items[$1].prio }) {
            let b = bounds()
            let x = min(max(items[i].rect.minX, b.L[i]), max(b.R[i], b.L[i]))
            items[i].x = x
            lo[i] = x
            hi[i] = x
        }
        guard let stuck = first.stuck else { return [] }
        // 卡住的那一组：同一排上、挪动范围连在一起的气泡
        var group: Set<Int> = [stuck]
        var grew = true
        func reach(_ i: Int) -> ClosedRange<CGFloat> {
            (items[i].rect.minX + items[i].range.lowerBound - gap)...(items[i].rect.maxX + items[i].range.upperBound + gap)
        }
        while grew {
            grew = false
            for i in 0..<n where !group.contains(i) {
                if group.contains(where: { linked(i, $0) && reach(i).overlaps(reach($0)) }) {
                    group.insert(i)
                    grew = true
                }
            }
        }
        return group.sorted()
    }

    func layout(_ controllers: [PetController], dt: Double, mouse: CGPoint) {
        var live: [PetController] = []
        for c in controllers {
            let b = c.bubble
            if c.isVisibleOnScreen,
               b.plan(head: c.headPoint, feet: c.pos, ceiling: c.headCeiling, sitTop: c.sitHeadY, catHover: !c.dragging && c.hit(screenPoint: mouse), mouse: mouse) {
                live.append(c)
            } else {
                b.commit(body: nil, dt: dt)
                b.updateMouse(mouse)
            }
        }
        for c in live { c.bubble.peers = live.count; c.bubble.plainCapsule = false }
        // 要紧的在前
        live.sort {
            let a = $0.bubble, b = $1.bubble
            if a.boost != b.boost { return a.boost > b.boost }
            if a.rank != b.rank { return a.rank > b.rank }
            let ta = a.spec?.activity ?? 0, tb = b.spec?.activity ?? 0
            if ta != tb { return ta > tb }
            return $0.pet.id < $1.pet.id
        }
        let n = live.count
        var open = live.map { $0.bubble.wantsExpanded }
        var geos: [BubbleGeo] = []
        var items: [Item] = []
        var stuck: [Int] = []
        func build() {
            geos = (0..<n).map { live[$0].bubble.geometry(expanded: open[$0])! }
            items = (0..<n).map { i in
                let again = open[i] && wasCrowded.contains(ObjectIdentifier(live[i].bubble))
                return Item(rect: geos[i].ideal, tipX: geos[i].tip.x, range: geos[i].range, prio: i, pad: again ? BubbleLayout.regrow : 0)
            }
            stuck = BubbleLayout.solve(&items)
        }
        build()
        // 挪不开：卡住的那一组里只留最要紧的那个展开，其余的收成胶囊，再左右错开
        for _ in 0..<n {
            guard let keep = stuck.first, stuck.contains(where: { $0 != keep && open[$0] }) else { break }
            for i in stuck where i != keep { open[i] = false }
            build()
        }
        // 带项目名的胶囊比较宽。还是卡着，就让卡住的那一组胶囊只写状态（窄），再排一次
        func slim(_ group: [Int]) -> Bool {
            var changed = false
            for i in group where !open[i] && !live[i].bubble.plainCapsule {
                live[i].bubble.plainCapsule = true
                changed = true
            }
            return changed
        }
        if !stuck.isEmpty, !stuck.contains(where: { open[$0] }), slim(stuck) { build() }
        // 还是让不开：展开的那个抬高、尾巴拉长，胶囊们留在下面，绕开它的尾巴
        var lift = [CGFloat](repeating: 0, count: n)
        if let top = stuck.first(where: { open[$0] }) {
            let g = geos[top]
            let others = stuck.filter { $0 != top && BubbleLayout.rows(geos[$0].ideal, g.ideal) }
            if !others.isEmpty {
                var need: CGFloat, room: CGFloat
                if g.edge == .bottom {
                    need = others.map { geos[$0].ideal.maxY }.max()! + BubbleLayout.gap - g.ideal.minY
                    room = g.bounds.maxY - g.ideal.maxY
                } else {
                    need = g.ideal.maxY - (others.map { geos[$0].ideal.minY }.min()! - BubbleLayout.gap)
                    room = g.ideal.minY - g.bounds.minY
                }
                // 抬得开就抬；尾巴超过上限或者顶到屏幕边才让得开，就不抬了，下面按“盖住”处理
                if need > 0, need <= Bubble.maxTail - Bubble.tailH, need <= room { lift[top] = need }
            }
            if lift[top] > 0 {
                // 它在胶囊那一排只剩一根尾巴
                var rest = items
                let w = Bubble.wedgeW + 6
                func around() -> [Int] {
                    rest[top] = Item(rect: NSRect(x: g.tip.x - w / 2, y: g.ideal.minY, width: w, height: g.ideal.height),
                                     tipX: g.tip.x, range: 0...0, prio: top)
                    return BubbleLayout.solve(&rest)
                }
                // 胶囊绕不开尾巴：同样先让它们只写状态
                if !around().isEmpty, slim(Array(0..<n).filter { $0 != top }) {
                    build()
                    rest = items
                    _ = around()
                }
                for i in 0..<n where i != top { items[i].x = rest[i].x }
                items[top].x = g.ideal.minX
            }
        }

        // 最后摆在哪
        var rects: [NSRect] = (0..<n).map { i in
            var r = geos[i].ideal
            r.origin.x = items[i].x
            r.origin.y += (geos[i].edge == .bottom ? 1 : -1) * lift[i]
            return r
        }
        // 还是叠着的：展开的气泡盖在小胶囊上面，被盖住的胶囊淡出
        var covered = [Bool](repeating: false, count: n)
        var waiting = [Int](repeating: 0, count: n)
        for j in 0..<n where !open[j] {
            if let i = (0..<n).first(where: { open[$0] && $0 != j && rects[$0].insetBy(dx: -2, dy: -2).intersects(rects[j]) }) {
                covered[j] = true
                if live[j].bubble.rank >= 4 { waiting[i] += 1 }      // 它也在等你批准或回复
            }
        }

        var crowdedNow = Set<ObjectIdentifier>()
        var appeared = false
        for i in 0..<n {
            let b = live[i].bubble
            let crowded = b.wantsExpanded && !open[i]
            if crowded { crowdedNow.insert(ObjectIdentifier(b)) }
            b.waitingOthers = waiting[i]
            b.realize(expanded: open[i], crowded: crowded, mouse: mouse)
            if open[i], let g = b.geometry(expanded: true), g.ideal.size != rects[i].size {
                // “还有几个在等”让内容变了一点：按新尺寸摆，贴着猫的那条边不动
                if geos[i].edge == .top { rects[i].origin.y = rects[i].maxY - g.ideal.height }
                rects[i].size = g.ideal.size
            }
            if b.commit(body: rects[i], tail: Bubble.tailH + lift[i], covered: covered[i], dt: dt) { appeared = true }
            b.updateMouse(mouse)
        }
        wasCrowded = crowdedNow
        // 万一还有重叠（猫本身几乎重合），要紧的气泡在上面
        let key = live.map { $0.pet.id }.joined(separator: ",")
        if appeared || key != orderKey {
            orderKey = key
            for c in live.reversed() { c.bubble.bringToFront() }
        }
    }
}
