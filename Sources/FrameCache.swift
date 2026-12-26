import AppKit
import Compression
import zlib

// 边播边解码。
// 素材图集（一个动作一张大 PNG）整张解开要几百 MB，所以应用从不把整张图放在内存里：
// 第一次用到某张图集时，按行流式读 PNG（内存里只有一排格子），把每一格裁掉透明边、压缩后
// 写进缓存目录里一个可以按帧随机读的文件；播放时只把“当前帧前后十几帧”解成位图。
// 素材目录里的文件只读不写。

enum FrameCache {
    static let version = 3
    /// 缓存目录：CATPETS_CACHE > ~/Library/Caches/CatPets
    static var root: URL = {
        if let e = ProcessInfo.processInfo.environment["CATPETS_CACHE"], !e.isEmpty { return URL(fileURLWithPath: e, isDirectory: true) }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches")
        return base.appendingPathComponent("CatPets", isDirectory: true)
    }()

    /// 首次转换：后台一次只转一张（.utility）；马上要播的那张走另一条队列，不排在后面
    static let background = DispatchQueue(label: "catpets.cache.background", qos: .utility)
    static let urgent = DispatchQueue(label: "catpets.cache.urgent", qos: .userInitiated)
    /// 最近的转换记录（自测看耗时用）
    static var log: [[String: Any]] = []

    static func fnv(_ s: String) -> String {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return String(h, radix: 16)
    }

    /// 清掉没人用的缓存：缓存目录里不属于现在任何一只宠物、而且三天没动过的子文件夹（宠物删了、素材搬了位置留下的）。
    /// 后台慢慢做；只删缓存目录里的东西，素材不碰。自测实例不做（几份测试素材共用一个缓存目录）。
    static func sweep(keep: Set<String>) {
        background.async {
            let fm = FileManager.default
            guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey]) else { return }
            for u in items where !keep.contains(u.lastPathComponent) {
                let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                guard v?.isDirectory == true, let m = v?.contentModificationDate, Date().timeIntervalSince(m) > 3 * 86400 else { continue }
                // 只认自己建的那种文件夹：里面全是 .idx / .dat / .tmp
                let inside = (try? fm.contentsOfDirectory(atPath: u.path)) ?? []
                guard inside.allSatisfy({ $0.hasSuffix(".idx") || $0.hasSuffix(".dat") || $0.hasSuffix(".tmp") || $0 == ".DS_Store" }) else { continue }
                try? fm.removeItem(at: u)
                NSLog("CatPets: 清掉了没人用的帧缓存 %@", u.lastPathComponent)
            }
        }
    }

    /// 文件大小 + 修改时间：素材换过就重新转
    static func sourceKey(_ url: URL) -> String {
        let a = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let size = (a[.size] as? NSNumber)?.int64Value ?? -1
        let m = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(url.lastPathComponent):\(size):\(Int64(m * 1000))"
    }
}

/// 每格（帧）在缓存文件里的位置和量好的数据。各数组等长，下标 = 行 × 列数 + 列。
struct FrameIndex: Codable {
    var version = FrameCache.version
    var srcKey = ""
    var f = 1.0                 // 缓存的清晰度：每个 1x 像素几个像素
    var cellW = 0, cellH = 0    // 一格的像素尺寸
    var unitW = 0, unitH = 0    // 一格的 1x 尺寸
    var cols = 0, rows = 0
    var off: [Int] = [], len: [Int] = [], enc: [Int] = []       // 像素：偏移、压缩后长度、0 原样 / 1 LZFSE
    var bx: [Int] = [], by: [Int] = [], bw: [Int] = [], bh: [Int] = []   // 不透明部分的外框（格内像素，y 从上往下）
    var moff: [Int] = [], mx: [Int] = [], my: [Int] = [], mw: [Int] = [], mh: [Int] = []   // 1x 透明度表（每像素 1 位）
    var top: [Int] = [], bottom: [Int] = [], footLo: [Int] = [], footHi: [Int] = []
    var headX: [Double] = []    // 头部水平中心；没有就是 -1
    var bytes = 0               // 缓存文件大小
    var count: Int { off.count }
}

// MARK: 按行读 PNG

/// 只支持最常见的 8 位 RGB / RGBA、非隔行 PNG（素材都是这种）；别的格式返回 nil，由调用方退回整张解码。
/// 读出来的是预乘过透明度的 RGBA。
final class PNGBandReader {
    let width: Int
    let height: Int
    private let file: UnsafeMutablePointer<FILE>
    private var strm = z_stream()
    private let inBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: 1 << 16)
    private var chunkLeft = 0
    private let bpp: Int
    private let rowBytes: Int
    private let line: UnsafeMutablePointer<UInt8>
    private let prev: UnsafeMutablePointer<UInt8>
    private var inited = false

    init?(url: URL) {
        guard let f = fopen(url.path, "rb") else { return nil }
        var head = [UInt8](repeating: 0, count: 33)
        guard fread(&head, 1, 33, f) == 33, head[0] == 0x89, head[1] == 0x50,
              head[12] == 0x49, head[13] == 0x48, head[14] == 0x44, head[15] == 0x52 else { fclose(f); return nil }
        func be(_ i: Int) -> Int { Int(head[i]) << 24 | Int(head[i + 1]) << 16 | Int(head[i + 2]) << 8 | Int(head[i + 3]) }
        let w = be(16), h = be(20)
        let depth = head[24], color = head[25], interlace = head[28]
        guard w > 0, h > 0, depth == 8, color == 6 || color == 2, interlace == 0 else { fclose(f); return nil }
        width = w; height = h
        file = f
        bpp = color == 6 ? 4 : 3
        rowBytes = w * bpp
        line = UnsafeMutablePointer<UInt8>.allocate(capacity: rowBytes + 1)
        prev = UnsafeMutablePointer<UInt8>.allocate(capacity: rowBytes)
        prev.initialize(repeating: 0, count: rowBytes)
        guard inflateInit_(&strm, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            fclose(f); line.deallocate(); prev.deallocate(); inBuf.deallocate(); return nil
        }
        inited = true
    }

    deinit {
        if inited { inflateEnd(&strm) }
        fclose(file)
        line.deallocate(); prev.deallocate(); inBuf.deallocate()
    }

    /// 往输入缓冲里补数据（只取 IDAT 块的内容）
    private func refill() -> Bool {
        while chunkLeft == 0 {
            var h = [UInt8](repeating: 0, count: 8)
            guard fread(&h, 1, 8, file) == 8 else { return false }
            let n = Int(h[0]) << 24 | Int(h[1]) << 16 | Int(h[2]) << 8 | Int(h[3])
            if h[4] == 0x49, h[5] == 0x44, h[6] == 0x41, h[7] == 0x54 {       // IDAT
                if n == 0 { fseek(file, 4, SEEK_CUR); continue }
                chunkLeft = n
            } else if h[4] == 0x49, h[5] == 0x45, h[6] == 0x4E, h[7] == 0x44 { // IEND
                return false
            } else {
                fseek(file, n + 4, SEEK_CUR)
            }
        }
        let want = min(chunkLeft, 1 << 16)
        let got = fread(inBuf, 1, want, file)
        guard got > 0 else { return false }
        chunkLeft -= got
        if chunkLeft == 0 { fseek(file, 4, SEEK_CUR) }     // 这一块的 CRC
        strm.next_in = inBuf
        strm.avail_in = UInt32(got)
        return true
    }

    /// 接着读 n 行，写成预乘的 RGBA（n × width × 4 字节）
    func read(rows n: Int, into dst: UnsafeMutablePointer<UInt8>) -> Bool {
        let bpp = self.bpp, rowBytes = self.rowBytes
        for r in 0..<n {
            strm.next_out = line
            strm.avail_out = UInt32(rowBytes + 1)
            while strm.avail_out > 0 {
                if strm.avail_in == 0, !refill() { return false }
                let rc = inflate(&strm, Z_NO_FLUSH)
                if rc == Z_STREAM_END { if strm.avail_out > 0 { return false } }
                else if rc != Z_OK { return false }
            }
            let x = line + 1
            switch line[0] {
            case 1:
                var i = bpp
                while i < rowBytes { x[i] = x[i] &+ x[i - bpp]; i += 1 }
            case 2:
                var i = 0
                while i < rowBytes { x[i] = x[i] &+ prev[i]; i += 1 }
            case 3:
                var i = 0
                while i < bpp { x[i] = x[i] &+ (prev[i] >> 1); i += 1 }
                while i < rowBytes { x[i] = x[i] &+ UInt8((Int(x[i - bpp]) + Int(prev[i])) >> 1); i += 1 }
            case 4:
                var i = 0
                while i < bpp { x[i] = x[i] &+ prev[i]; i += 1 }
                while i < rowBytes {
                    let a = Int(x[i - bpp]), b = Int(prev[i]), c = Int(prev[i - bpp])
                    let p = a + b - c
                    let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
                    let pred = (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c)
                    x[i] = x[i] &+ UInt8(pred)
                    i += 1
                }
            default: break
            }
            memcpy(prev, x, rowBytes)
            let out = dst + r * width * 4
            if bpp == 4 {
                var i = 0
                while i < rowBytes {
                    let a = UInt32(x[i + 3])
                    if a == 255 {
                        out[i] = x[i]; out[i + 1] = x[i + 1]; out[i + 2] = x[i + 2]; out[i + 3] = 255
                    } else if a == 0 {
                        out[i] = 0; out[i + 1] = 0; out[i + 2] = 0; out[i + 3] = 0
                    } else {
                        out[i] = UInt8((UInt32(x[i]) * a + 127) / 255)
                        out[i + 1] = UInt8((UInt32(x[i + 1]) * a + 127) / 255)
                        out[i + 2] = UInt8((UInt32(x[i + 2]) * a + 127) / 255)
                        out[i + 3] = UInt8(a)
                    }
                    i += 4
                }
            } else {
                for p in 0..<width {
                    out[p * 4] = x[p * 3]; out[p * 4 + 1] = x[p * 3 + 1]; out[p * 4 + 2] = x[p * 3 + 2]; out[p * 4 + 3] = 255
                }
            }
        }
        return true
    }
}

// MARK: 转换

extension FrameCache {
    private static let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    static let bgra = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// 把一张图集转成按帧随机读的缓存。哪个线程都能调；内存里同时只有一排格子。
    /// unitSheet / unitCell：整张图和一格的 1x 尺寸；f：要的清晰度。
    static func build(src: URL, f want: CGFloat, unitSheet: (Int, Int), unitCell: (Int, Int), idxURL: URL, datURL: URL) -> FrameIndex? {
        let t0 = CACurrentMediaTime()
        let key = sourceKey(src)
        var band: UnsafeMutablePointer<UInt8>
        let srcW: Int, srcH: Int
        var reader: PNGBandReader? = PNGBandReader(url: src)
        var whole: UnsafeMutablePointer<UInt8>? = nil      // 读不了的格式：整张解码（占内存，只是兜底）
        if let r = reader { srcW = r.width; srcH = r.height }
        else {
            guard let s = CGImageSourceCreateWithURL(src as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let img = CGImageSourceCreateImageAtIndex(s, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            srcW = img.width; srcH = img.height
            let mem = UnsafeMutablePointer<UInt8>.allocate(capacity: srcW * srcH * 4)
            guard let ctx = CGContext(data: mem, width: srcW, height: srcH, bitsPerComponent: 8, bytesPerRow: srcW * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { mem.deallocate(); return nil }
            ctx.setBlendMode(.copy)
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
            whole = mem
        }
        defer { whole?.deallocate() }
        let (cw, ch) = unitCell
        let cols = unitSheet.0 / cw
        guard cols > 0, srcW % cols == 0 else { return nil }
        let scw = srcW / cols
        let srcF = CGFloat(scw) / CGFloat(cw)
        let sch = Int((CGFloat(ch) * srcF).rounded())
        let rows = srcH / max(sch, 1)
        guard sch > 0, rows > 0 else { return nil }
        let f = min(want, srcF)
        let ow = Int((CGFloat(cw) * f).rounded()), oh = Int((CGFloat(ch) * f).rounded())
        guard ow > 0, oh > 0 else { return nil }
        let fx = CGFloat(ow) / CGFloat(cw), fy = CGFloat(oh) / CGFloat(ch)

        band = UnsafeMutablePointer<UInt8>.allocate(capacity: srcW * sch * 4)
        defer { band.deallocate() }
        let cell = UnsafeMutablePointer<UInt8>.allocate(capacity: ow * oh * 4)
        defer { cell.deallocate() }
        guard let ctx = CGContext(data: cell, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: ow * 4, space: space, bitmapInfo: bgra) else { return nil }
        ctx.setBlendMode(.copy)
        ctx.interpolationQuality = (ow == scw && oh == sch) ? .none : .high
        let scratchCap = ow * oh * 4 + 4096
        let pix = UnsafeMutablePointer<UInt8>.allocate(capacity: scratchCap)
        let comp = UnsafeMutablePointer<UInt8>.allocate(capacity: scratchCap)
        defer { pix.deallocate(); comp.deallocate() }

        try? FileManager.default.createDirectory(at: datURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = datURL.appendingPathExtension("tmp")
        guard let out = fopen(tmp.path, "wb") else { return nil }
        var ok = true
        var idx = FrameIndex()
        idx.srcKey = key; idx.f = Double(f)
        idx.cellW = ow; idx.cellH = oh; idx.unitW = cw; idx.unitH = ch; idx.cols = cols; idx.rows = rows
        var pos = 0
        var maskBits = [UInt8]()

        rowsLoop: for gr in 0..<rows {
            if let r = reader {
                if !r.read(rows: sch, into: band) { ok = false; break rowsLoop }
            } else if let w = whole {
                memcpy(band, w + gr * sch * srcW * 4, srcW * sch * 4)
            }
            guard let provider = CGDataProvider(dataInfo: nil, data: band, size: srcW * sch * 4, releaseData: { _, _, _ in }),
                  let bandImg = CGImage(width: srcW, height: sch, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: srcW * 4, space: space,
                                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                                        decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { ok = false; break }
            for col in 0..<cols {
                autoreleasepool {
                    // 这一格是不是全透明（看原图，省一次绘制）
                    var any = false
                    scan: for y in 0..<sch {
                        let p = band + (y * srcW + col * scw) * 4
                        var x = 3
                        while x < scw * 4 { if p[x] != 0 { any = true; break scan }; x += 4 }
                    }
                    var x0 = ow, x1 = 0, y0 = oh, y1 = 0
                    if any, let c = bandImg.cropping(to: CGRect(x: col * scw, y: 0, width: scw, height: sch)) {
                        ctx.draw(c, in: CGRect(x: 0, y: 0, width: ow, height: oh))
                        for y in 0..<oh {
                            let p = cell + y * ow * 4
                            var lo = -1, hi = -1
                            for x in 0..<ow where p[x * 4 + 3] != 0 { if lo < 0 { lo = x }; hi = x }
                            if lo >= 0 {
                                x0 = min(x0, lo); x1 = max(x1, hi + 1)
                                if y0 == oh { y0 = y }
                                y1 = y + 1
                            }
                        }
                    }
                    if x1 <= x0 || y1 <= y0 {
                        idx.off.append(pos); idx.len.append(0); idx.enc.append(0)
                        idx.bx.append(0); idx.by.append(0); idx.bw.append(0); idx.bh.append(0)
                        idx.moff.append(pos); idx.mx.append(0); idx.my.append(0); idx.mw.append(0); idx.mh.append(0)
                        idx.top.append(ch); idx.bottom.append(ch); idx.footLo.append(-1); idx.footHi.append(-1); idx.headX.append(-1)
                        return
                    }
                    let bw = x1 - x0, bh = y1 - y0, n = bw * bh * 4
                    for y in 0..<bh { memcpy(pix + y * bw * 4, cell + ((y0 + y) * ow + x0) * 4, bw * 4) }
                    // 每行减上一行再压，照片质感的毛能多压掉一截
                    var y = bh - 1
                    while y > 0 {
                        let a = pix + y * bw * 4, b = a - bw * 4
                        var i = 0
                        while i < bw * 4 { a[i] = a[i] &- b[i]; i += 1 }
                        y -= 1
                    }
                    var clen = compression_encode_buffer(comp, scratchCap, pix, n, nil, COMPRESSION_LZFSE)
                    var enc = 1
                    var srcPtr = comp
                    if clen == 0 || clen >= n { clen = n; enc = 0; srcPtr = pix }
                    if fwrite(srcPtr, 1, clen, out) != clen { ok = false }
                    idx.off.append(pos); idx.len.append(clen); idx.enc.append(enc)
                    idx.bx.append(x0); idx.by.append(y0); idx.bw.append(bw); idx.bh.append(bh)
                    pos += clen

                    // 1x 透明度表：每个 1x 像素取它中心那个像素的透明度
                    func alpha(_ ux: Int, _ uy: Int) -> UInt8 {
                        let px = min(Int((CGFloat(ux) + 0.5) * fx), ow - 1), py = min(Int((CGFloat(uy) + 0.5) * fy), oh - 1)
                        return cell[(py * ow + px) * 4 + 3]
                    }
                    var mx0 = cw, mx1 = 0, my0 = ch, my1 = 0
                    let ux0 = max(Int(CGFloat(x0) / fx) - 1, 0), ux1 = min(Int(CGFloat(x1) / fx) + 1, cw)
                    let uy0 = max(Int(CGFloat(y0) / fy) - 1, 0), uy1 = min(Int(CGFloat(y1) / fy) + 1, ch)
                    for uy in uy0..<uy1 {
                        for ux in ux0..<ux1 where alpha(ux, uy) > 40 {
                            mx0 = min(mx0, ux); mx1 = max(mx1, ux + 1); my0 = min(my0, uy); my1 = max(my1, uy + 1)
                        }
                    }
                    if mx1 <= mx0 || my1 <= my0 {
                        idx.moff.append(pos); idx.mx.append(0); idx.my.append(0); idx.mw.append(0); idx.mh.append(0)
                        idx.top.append(ch); idx.bottom.append(ch); idx.footLo.append(-1); idx.footHi.append(-1); idx.headX.append(-1)
                        return
                    }
                    let mw = mx1 - mx0, mh = my1 - my0
                    maskBits = [UInt8](repeating: 0, count: (mw * mh + 7) / 8)
                    var lo = [Int](repeating: -1, count: mh), hi = [Int](repeating: -1, count: mh)
                    for uy in 0..<mh {
                        for ux in 0..<mw where alpha(mx0 + ux, my0 + uy) > 40 {
                            let i = uy * mw + ux
                            maskBits[i >> 3] |= 1 << UInt8(i & 7)
                            if lo[uy] < 0 { lo[uy] = ux }
                            hi[uy] = ux
                        }
                    }
                    if fwrite(maskBits, 1, maskBits.count, out) != maskBits.count { ok = false }
                    idx.moff.append(pos); idx.mx.append(mx0); idx.my.append(my0); idx.mw.append(mw); idx.mh.append(mh)
                    pos += maskBits.count
                    // 头顶、脚底、贴地那一段、头的水平中心（和以前从整张透明度表量的是同一套定义）
                    let top = my0, bottom = my1
                    idx.top.append(top); idx.bottom.append(bottom)
                    let bandH = max(Int(Double(bottom - top) * 0.08), 2)
                    var flo = cw, fhi = 0
                    for uy in max(mh - bandH, 0)..<mh where lo[uy] >= 0 { flo = min(flo, mx0 + lo[uy]); fhi = max(fhi, mx0 + hi[uy] + 1) }
                    idx.footLo.append(flo < fhi ? flo : -1); idx.footHi.append(flo < fhi ? fhi : -1)
                    var sum = 0.0, cnt = 0.0
                    for uy in 0..<min(max(Int(Double(bottom - top) * 0.25), 2), mh) where lo[uy] >= 0 {
                        for ux in lo[uy]...hi[uy] {
                            let i = uy * mw + ux
                            if maskBits[i >> 3] & (1 << UInt8(i & 7)) != 0 { sum += Double(mx0 + ux); cnt += 1 }
                        }
                    }
                    idx.headX.append(cnt > 0 ? sum / cnt : -1)
                }
                if !ok { break rowsLoop }
            }
        }
        reader = nil
        fclose(out)
        guard ok else { try? FileManager.default.removeItem(at: tmp); return nil }
        idx.bytes = pos
        guard let json = try? JSONEncoder().encode(idx) else { try? FileManager.default.removeItem(at: tmp); return nil }
        try? FileManager.default.removeItem(at: idxURL)      // 先让旧索引失效，再换数据
        try? FileManager.default.removeItem(at: datURL)
        do {
            try FileManager.default.moveItem(at: tmp, to: datURL)
            try json.write(to: idxURL, options: .atomic)
        } catch { return nil }
        let ms = (CACurrentMediaTime() - t0) * 1000
        let rec: [String: Any] = ["sheet": src.lastPathComponent, "ms": ms.rounded(), "frames": idx.count, "f": Double(f),
                                  "cacheMB": Double(pos) / 1048576, "rawMB": Double(srcW * srcH * 4) / 1048576, "streamed": whole == nil]
        DispatchQueue.main.async {
            FrameCache.log.append(rec)
            if FrameCache.log.count > 300 { FrameCache.log.removeFirst(100) }
        }
        return idx
    }

    /// 读现成的缓存；素材换过、清晰度不同、文件不全都算没有
    static func open(src: URL, f: CGFloat, idxURL: URL, datURL: URL) -> FrameIndex? {
        guard let d = try? Data(contentsOf: idxURL), let idx = try? JSONDecoder().decode(FrameIndex.self, from: d),
              idx.version == version, idx.srcKey == sourceKey(src), abs(idx.f - Double(f)) < 0.0005 else { return nil }
        let size = ((try? FileManager.default.attributesOfItem(atPath: datURL.path))?[.size] as? NSNumber)?.intValue ?? -1
        return size == idx.bytes ? idx : nil
    }
}

// MARK: 播放时的帧

/// 解好的一帧：裁掉透明边之后的位图 + 这一帧的 1x 透明度表
final class DecodedFrame {
    let image: CGImage?          // 全透明的帧是 nil
    let box: CGRect              // 位图在格子里的位置（1x 单位，y 从上往下）
    let bytes: Int
    private let mx: Int, my: Int, mw: Int, mh: Int
    private let bits: [UInt8]

    init(image: CGImage?, box: CGRect, bytes: Int, mask: (Int, Int, Int, Int), bits: [UInt8]) {
        self.image = image; self.box = box; self.bytes = bytes
        mx = mask.0; my = mask.1; mw = mask.2; mh = mask.3
        self.bits = bits
    }

    @inline(__always) func opaque(x: Int, y: Int) -> Bool {
        let ux = x - mx, uy = y - my
        if ux < 0 || uy < 0 || ux >= mw || uy >= mh { return false }
        let i = uy * mw + ux
        return bits[i >> 3] & (1 << UInt8(i & 7)) != 0
    }
}

/// 一张图集的缓存文件 + 现在解码着的那几帧。
/// 主线程说“我要这些帧”（当前帧前后一小段），别的自动放掉；缺的在后台按顺序解。
final class FrameStore {
    let index: FrameIndex
    private let fd: Int32
    private let queue: DispatchQueue
    private(set) var frames: [Int: DecodedFrame] = [:]
    private var wanted: Set<Int> = []      // 主线程改；解码线程只读（加锁）
    private let lock = NSLock()
    private var pending: Set<Int> = []
    private var waiters: [(Set<Int>, () -> Void)] = []
    /// 自测统计
    static var decodeCount = 0
    static var decodeMsSum = 0.0
    static var decodeMsMax = 0.0

    init?(index: FrameIndex, dat: URL, name: String) {
        let f = Darwin.open(dat.path, O_RDONLY)
        guard f >= 0 else { return nil }
        fd = f
        self.index = index
        queue = DispatchQueue(label: "catpets.frames." + name, qos: .userInitiated)
    }

    deinit { close(fd) }

    var decodedBytes: Int { frames.values.reduce(0) { $0 + $1.bytes } }

    /// 这一帧的 1x 透明度表（每像素 1 位，按 index 里的 mx/my/mw/mh 摆）
    func maskBits(_ i: Int) -> [UInt8]? {
        guard i >= 0, i < index.count else { return nil }
        var bits = [UInt8](repeating: 0, count: (index.mw[i] * index.mh[i] + 7) / 8)
        if !bits.isEmpty, pread(fd, &bits, bits.count, off_t(index.moff[i])) != bits.count { return nil }
        return bits
    }

    /// 哪个线程都能调
    func decode(_ i: Int) -> DecodedFrame? {
        guard i >= 0, i < index.count else { return nil }
        let t0 = CACurrentMediaTime()
        let f = CGFloat(index.f)
        var bits = [UInt8](repeating: 0, count: (index.mw[i] * index.mh[i] + 7) / 8)
        if !bits.isEmpty, pread(fd, &bits, bits.count, off_t(index.moff[i])) != bits.count { return nil }
        let mask = (index.mx[i], index.my[i], index.mw[i], index.mh[i])
        let bw = index.bw[i], bh = index.bh[i], n = bw * bh * 4
        guard n > 0, index.len[i] > 0 else {
            return DecodedFrame(image: nil, box: .zero, bytes: bits.count, mask: mask, bits: bits)
        }
        guard let data = NSMutableData(length: n) else { return nil }
        let dst = data.mutableBytes.assumingMemoryBound(to: UInt8.self)
        if index.enc[i] == 0 {
            guard pread(fd, dst, n, off_t(index.off[i])) == n else { return nil }
        } else {
            let clen = index.len[i]
            let src = UnsafeMutablePointer<UInt8>.allocate(capacity: clen)
            defer { src.deallocate() }
            guard pread(fd, src, clen, off_t(index.off[i])) == clen,
                  compression_decode_buffer(dst, n, src, clen, nil, COMPRESSION_LZFSE) == n else { return nil }
        }
        let stride = bw * 4
        for y in 1..<max(bh, 1) {
            let a = dst + y * stride, b = a - stride
            var k = 0
            while k < stride { a[k] = a[k] &+ b[k]; k += 1 }
        }
        guard let provider = CGDataProvider(data: data),
              let img = CGImage(width: bw, height: bh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGBitmapInfo(rawValue: FrameCache.bgra), provider: provider, decode: nil,
                                shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let box = CGRect(x: CGFloat(index.bx[i]) / f, y: CGFloat(index.by[i]) / f, width: CGFloat(bw) / f, height: CGFloat(bh) / f)
        let ms = (CACurrentMediaTime() - t0) * 1000
        DispatchQueue.main.async {
            FrameStore.decodeCount += 1
            FrameStore.decodeMsSum += ms
            FrameStore.decodeMsMax = max(FrameStore.decodeMsMax, ms)
        }
        return DecodedFrame(image: img, box: box, bytes: n + bits.count, mask: mask, bits: bits)
    }

    /// 主线程：现在要留着的帧，按要用的先后排。不在里面的马上放掉，缺的去后台解。
    func request(_ list: [Int]) {
        let set = Set(list)
        if set != wanted {
            lock.lock(); wanted = set; lock.unlock()
            for k in frames.keys where !set.contains(k) { frames[k] = nil }
        }
        for i in list where frames[i] == nil && !pending.contains(i) && i >= 0 && i < index.count {
            pending.insert(i)
            queue.async { [weak self] in
                guard let self = self else { return }
                // 排到的时候已经不要了（动作切走了）：不白解
                self.lock.lock()
                let still = self.wanted.contains(i)
                self.lock.unlock()
                let fr = still ? self.decode(i) : nil
                DispatchQueue.main.async {
                    self.pending.remove(i)
                    if let fr = fr, self.wanted.contains(i) { self.frames[i] = fr }
                    self.flush()
                }
            }
        }
    }

    /// 主线程上当场解（自测定格用，待机第一帧也用）
    func loadNow(_ i: Int) -> DecodedFrame? {
        if let f = frames[i] { return f }
        guard let f = decode(i) else { return nil }
        if wanted.contains(i) { frames[i] = f }
        return f
    }

    /// 这些帧都解好了回调（要先 request 过，否则等不到）
    func whenLoaded(_ list: [Int], _ done: @escaping () -> Void) {
        let need = Set(list.filter { $0 >= 0 && $0 < index.count })
        if need.allSatisfy({ frames[$0] != nil }) { done(); return }
        waiters.append((need, done))
    }

    private func flush() {
        if waiters.isEmpty { return }
        var keep: [(Set<Int>, () -> Void)] = []
        var fire: [() -> Void] = []
        for w in waiters {
            // 不再要的帧不会来了，别让等的人一直等
            if w.0.allSatisfy({ frames[$0] != nil || !wanted.contains($0) }) { fire.append(w.1) } else { keep.append(w) }
        }
        waiters = keep
        fire.forEach { $0() }
    }
}
