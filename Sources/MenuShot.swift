import AppKit

/// 自测：把菜单内容画成图（合成图，不是真菜单的截屏）。内容取自 fillMenu 现做出来的菜单项。
enum MenuShot {
    private static let rowH: CGFloat = 22, sepH: CGFloat = 11, padX: CGFloat = 14, checkW: CGFloat = 16

    private static func width(_ m: NSMenu, font: NSFont) -> CGFloat {
        var w: CGFloat = 120
        for it in m.items where !it.isSeparatorItem {
            var x = padX + checkW + CGFloat(it.indentationLevel) * 12
            if let im = it.image { x += im.size.width + 6 }
            x += (it.title as NSString).size(withAttributes: [.font: font]).width
            x += it.submenu != nil ? 30 : padX
            w = max(w, x)
        }
        return ceil(w)
    }
    private static func height(_ m: NSMenu) -> CGFloat { m.items.reduce(10) { $0 + ($1.isSeparatorItem ? sepH : rowH) } }

    /// 画一块菜单板；返回 highlight 那一行的中线 y（没有则 nil）
    private static func panel(_ m: NSMenu, at o: CGPoint, w: CGFloat, dark: Bool, font: NSFont, highlight: String?) -> CGFloat? {
        let h = height(m)
        let r = NSRect(x: o.x, y: o.y - h, width: w, height: h)
        let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowBlurRadius = 14; sh.shadowOffset = NSSize(width: 0, height: -5)
        sh.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.55 : 0.28); sh.set()
        (dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.955, alpha: 1)).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        (dark ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.14)).setStroke()
        path.lineWidth = 0.5; path.stroke()
        var y = r.maxY - 5
        var mid: CGFloat? = nil
        let text = dark ? NSColor(white: 1, alpha: 0.88) : NSColor(white: 0, alpha: 0.86)
        let dim = dark ? NSColor(white: 1, alpha: 0.30) : NSColor(white: 0, alpha: 0.30)
        for it in m.items {
            if it.isSeparatorItem {
                (dark ? NSColor(white: 1, alpha: 0.13) : NSColor(white: 0, alpha: 0.11)).setFill()
                NSRect(x: r.minX + padX, y: y - sepH / 2 - 0.5, width: w - padX * 2, height: 1).fill()
                y -= sepH
                continue
            }
            let row = NSRect(x: r.minX + 5, y: y - rowH, width: w - 10, height: rowH)
            let hot = highlight != nil && it.title == highlight
            if hot {
                NSColor(calibratedRed: 0.04, green: 0.42, blue: 0.96, alpha: 1).setFill()
                NSBezierPath(roundedRect: row, xRadius: 4, yRadius: 4).fill()
                mid = row.midY
            }
            let color = hot ? NSColor.white : (it.isEnabled ? text : dim)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            var x = r.minX + padX
            if it.state == .on { ("✓" as NSString).draw(at: CGPoint(x: x - 2, y: row.minY + 3), withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: color]) }
            x += checkW + CGFloat(it.indentationLevel) * 12
            if let im = it.image {
                im.draw(in: NSRect(x: x, y: row.midY - im.size.height / 2, width: im.size.width, height: im.size.height),
                        from: .zero, operation: .sourceOver, fraction: it.isEnabled ? 1 : 0.4)
                x += im.size.width + 6
            }
            (it.title as NSString).draw(at: CGPoint(x: x, y: row.minY + 3), withAttributes: attrs)
            if it.submenu != nil {
                ("›" as NSString).draw(at: CGPoint(x: row.maxX - 14, y: row.minY + 2), withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: color])
            }
            y -= rowH
        }
        return mid
    }

    static func png(app: AppDelegate, dark: Bool) -> Data? {
        let main = NSMenu(); app.fillMenu(main)
        let font = NSFont.menuFont(ofSize: 13)
        let sub = main.items.first { $0.title == "宠物" }?.submenu
        let mw = width(main, font: font), mh = height(main)
        let sw = sub.map { width($0, font: font) } ?? 0, shh = sub.map { height($0) } ?? 0
        let barH: CGFloat = 24, pad: CGFloat = 26
        let W = pad + mw + sw + pad + 4, H = barH + max(mh, shh + 60) + pad + 10
        let k: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * k), pixelsHigh: Int(H * k), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x: k, y: k)
        // 桌面底色 + 菜单栏
        (dark ? NSColor(calibratedRed: 0.16, green: 0.18, blue: 0.22, alpha: 1) : NSColor(calibratedRed: 0.80, green: 0.85, blue: 0.90, alpha: 1)).setFill()
        NSRect(x: 0, y: 0, width: W, height: H).fill()
        (dark ? NSColor(white: 0.10, alpha: 0.92) : NSColor(white: 0.97, alpha: 0.92)).setFill()
        NSRect(x: 0, y: H - barH, width: W, height: barH).fill()
        // 爪印（点开时带高亮底）和小圆点
        let iconBox = NSRect(x: pad, y: H - barH + 1, width: 30, height: barH - 2)
        (dark ? NSColor(white: 1, alpha: 0.18) : NSColor(white: 0, alpha: 0.12)).setFill()
        NSBezierPath(roundedRect: iconBox, xRadius: 4, yRadius: 4).fill()
        if #available(macOS 11.0, *), let paw = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: nil) {
            let tint = dark ? NSColor.white : NSColor(white: 0.1, alpha: 1)
            let s = paw.size
            let t = NSImage(size: s, flipped: false) { r in
                paw.draw(in: r); tint.set(); r.fill(using: .sourceAtop); return true
            }
            t.draw(in: NSRect(x: iconBox.midX - s.width / 2, y: iconBox.midY - s.height / 2, width: s.width, height: s.height))
        }
        if let kind = app.statusDotKind {
            let d = NSRect(x: iconBox.maxX - 9, y: iconBox.maxY - 9, width: 7, height: 7)
            (kind == "red" ? NSColor.systemRed : NSColor.systemOrange).setFill()
            NSBezierPath(ovalIn: d).fill()
            NSColor.black.withAlphaComponent(0.25).setStroke()
            let ring = NSBezierPath(ovalIn: d.insetBy(dx: 0.25, dy: 0.25)); ring.lineWidth = 0.5; ring.stroke()
        }
        let top = H - barH - 2
        let mid = panel(main, at: CGPoint(x: pad, y: top), w: mw, dark: dark, font: font, highlight: sub != nil ? "宠物" : nil)
        if let sub = sub, let m = mid {
            _ = panel(sub, at: CGPoint(x: pad + mw - 3, y: min(m + rowH / 2 + 5, top)), w: sw, dark: dark, font: font, highlight: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
