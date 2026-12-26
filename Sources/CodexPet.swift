import AppKit
import Compression
import CryptoKit

/// 导入 GPT / Codex 的自定义宠物：读用户亲手选的那一份（文件夹、pet.json 或 zip），查过、转成 deskpets-1，装进应用自己的素材文件夹。
/// 外来文件一律不信：zip 不往磁盘上解，只在内存里取要用的两个文件；所有上限在读之前就查；图片重新编码，不原样拷。
/// 应用不找、不扫、不写 ~/.codex。
struct ImportError: Error, Equatable {
    let text: String
    init(_ t: String) { text = t }
}

/// 从包里取出来的两样东西
struct CodexPackage {
    var id: String
    var name: String
    var about: String
    var image: Data
}

enum CodexSource {
    static let maxTotal = 100 * 1024 * 1024     // zip 本身、解开以后，都不超过这么大
    static let maxFiles = 500
    static let maxImage = 50 * 1024 * 1024
    static let maxJSON = 256 * 1024

    static func read(_ picked: URL) throws -> CodexPackage {
        var st = stat()
        guard stat(picked.path, &st) == 0 else { throw ImportError("选的东西打不开，可能已经被挪走了。") }
        if st.st_mode & S_IFMT == S_IFDIR { return try fromFolder(picked) }
        if picked.pathExtension.lowercased() == "json" {
            guard picked.lastPathComponent == "pet.json" else { throw ImportError("要选名字叫 pet.json 的那个文件，或者它所在的文件夹。") }
            return try fromFolder(picked.deletingLastPathComponent())
        }
        guard Int(st.st_size) <= maxTotal else { throw ImportError("这个压缩包超过 100 MB，超出能导入的上限，没有打开它。") }
        guard let d = try? Data(contentsOf: picked, options: .mappedIfSafe) else { throw ImportError("选的文件读不了。") }
        guard d.count > 4, d[d.startIndex] == 0x50, d[d.startIndex + 1] == 0x4B else { throw ImportError("这不是宠物文件夹、pet.json 或 zip 压缩包。") }
        return try fromZip(d)
    }

    // MARK: 文件夹

    private static func fromFolder(_ dir: URL) throws -> CodexPackage {
        let root = dir.resolvingSymlinksInPath()
        guard let js = try file(root, "pet.json", max: maxJSON, tooBig: "pet.json 大得不正常，没有打开它。") else { throw ImportError("这个文件夹里没有 pet.json，不是 GPT 宠物。") }
        return try package(js) { rel in try file(root, rel, max: maxImage, tooBig: "动作图文件超过 50 MB，没有打开它。") }
    }

    /// 逐级查过去，哪一级是软链接都不跟；只认普通文件。没有这个文件返回 nil
    private static func file(_ root: URL, _ rel: String, max: Int, tooBig: String) throws -> Data? {
        var path = root.path
        for part in rel.split(separator: "/") where part != "." {
            path += "/" + part
            var st = stat()
            guard lstat(path, &st) == 0 else { return nil }
            if st.st_mode & S_IFMT == S_IFLNK { throw ImportError("包里的 \(Lacks.clean(rel, max: 40)) 是一个链接，指到别的地方，没有打开它。") }
        }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw ImportError("包里的 \(Lacks.clean(rel, max: 40)) 读不了。") }
        let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { throw ImportError("包里的 \(Lacks.clean(rel, max: 40)) 不是普通文件。") }
        guard Int(st.st_size) <= max else { throw ImportError(tooBig) }
        return fh.readData(ofLength: max)
    }

    // MARK: pet.json

    private static func package(_ js: Data, image: (String) throws -> Data?) throws -> CodexPackage {
        guard let o = (try? JSONSerialization.jsonObject(with: js)) as? [String: Any] else { throw ImportError("pet.json 的内容坏了，读不出来。") }
        guard let rel = o["spritesheetPath"] as? String, !rel.isEmpty else { throw ImportError("pet.json 里没有写动作图是哪个文件（spritesheetPath）。") }
        guard safe(rel) else { throw ImportError("pet.json 里写的动作图位置在包外面，没有打开它。") }
        let id = Lacks.clean(o["id"] as? String ?? "", max: 80)
        var name = Lacks.clean(o["displayName"] as? String ?? "", max: 24)
        if name.isEmpty { name = Lacks.clean(id, max: 24) }
        guard !name.isEmpty else { throw ImportError("pet.json 里没有写宠物的名字（id 和 displayName 都没有）。") }
        guard let img = try image(rel) else { throw ImportError("包里缺动作图文件 \(Lacks.clean(rel, max: 40))。") }
        return CodexPackage(id: id.isEmpty ? name : id, name: name, about: Lacks.clean(o["description"] as? String ?? "", max: 200), image: img)
    }

    /// 相对路径，不往外走
    static func safe(_ p: String) -> Bool {
        !p.hasPrefix("/") && !p.hasPrefix("~") && !p.contains("\\") && !p.contains("\0") && !p.contains("://") && !p.split(separator: "/").contains("..")
            && !(p.count > 1 && p[p.index(after: p.startIndex)] == ":")
    }

    // MARK: zip（自己读目录表，只在内存里解要用的那两个文件）

    private struct Entry { let name: String, method: Int, packed: Int, size: Int, crc: UInt32, offset: Int }

    private static func fromZip(_ d: Data) throws -> CodexPackage {
        let list = try entries(d)
        let jsons = list.filter { ($0.name as NSString).lastPathComponent == "pet.json" }
        guard let js = jsons.first else { throw ImportError("压缩包里没有 pet.json，不是 GPT 宠物。") }
        guard jsons.count == 1 else { throw ImportError("压缩包里有 \(jsons.count) 个 pet.json。请一次只导入一只。") }
        guard js.size <= maxJSON else { throw ImportError("pet.json 大得不正常，没有打开它。") }
        let base = (js.name as NSString).deletingLastPathComponent
        return try package(try unpack(d, js)) { rel in
            let want = (base.isEmpty ? "" : base + "/") + rel.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
            guard let e = list.first(where: { $0.name == want }) else { return nil }
            guard e.size <= maxImage else { throw ImportError("动作图文件超过 50 MB，没有打开它。") }
            return try unpack(d, e)
        }
    }

    private static let broken = ImportError("压缩包坏了，打不开。")
    private static func u16(_ d: Data, _ i: Int) -> Int { Int(d[d.startIndex + i]) | Int(d[d.startIndex + i + 1]) << 8 }
    private static func u32(_ d: Data, _ i: Int) -> Int { u16(d, i) | u16(d, i + 2) << 16 }

    /// 目录表里每一项都查过才返回；有一项不对整个包都不用
    private static func entries(_ d: Data) throws -> [Entry] {
        guard d.count >= 22 else { throw broken }
        var end = d.count - 22
        let stop = max(0, end - 65535)
        while end >= stop, u32(d, end) != 0x06054b50 { end -= 1 }
        guard end >= stop else { throw broken }
        let count = u16(d, end + 10), start = u32(d, end + 16)
        guard count != 0xFFFF, start != 0xFFFFFFFF else { throw ImportError("压缩包里的文件太多或太大，没有打开它。") }
        guard count <= maxFiles else { throw ImportError("压缩包里有 \(count) 个文件，超出能导入的上限（\(maxFiles) 个），没有打开它。") }
        var out: [Entry] = [], seen = Set<String>(), total = 0, p = start
        for _ in 0..<count {
            guard p + 46 <= end, u32(d, p) == 0x02014b50 else { throw broken }
            let n = u16(d, p + 28), next = p + 46 + n + u16(d, p + 30) + u16(d, p + 32)
            guard next <= end else { throw broken }
            let raw = d.subdata(in: (d.startIndex + p + 46)..<(d.startIndex + p + 46 + n))
            let name = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? ""
            guard !name.isEmpty, safe(name) else { throw ImportError("压缩包里有文件想放到包外面去，这个包不安全，没有导入。") }
            if (u32(d, p + 38) >> 16) & 0xF000 == 0xA000 { throw ImportError("压缩包里有指向别处的链接，这个包不安全，没有导入。") }
            total += u32(d, p + 24)
            guard total <= maxTotal else { throw ImportError("压缩包解开后超过 100 MB，超出能导入的上限，没有打开它。") }
            let e = Entry(name: name, method: u16(d, p + 10), packed: u32(d, p + 20), size: u32(d, p + 24), crc: UInt32(u32(d, p + 16)), offset: u32(d, p + 42))
            let junk = name.hasPrefix("__MACOSX/") || name.hasSuffix("/")     // 访达压缩时带的附属文件、文件夹本身
            if !junk {
                guard seen.insert(name).inserted else { throw ImportError("压缩包里有两个同名的文件，分不清用哪个，没有导入。") }
                if u16(d, p + 8) & 1 != 0 { throw ImportError("压缩包设了密码，打不开。请先解开再选文件夹。") }
                out.append(e)
            }
            p = next
        }
        return out
    }

    /// 解一个文件。目录表里写多大就只给多大的地方，多出来一个字节都算坏包（防“看着小、解开巨大”）
    private static func unpack(_ d: Data, _ e: Entry) throws -> Data {
        guard e.offset + 30 <= d.count, u32(d, e.offset) == 0x04034b50 else { throw broken }
        let at = e.offset + 30 + u16(d, e.offset + 26) + u16(d, e.offset + 28)
        guard at + e.packed <= d.count, e.size > 0, e.packed > 0 else { throw broken }
        let src = d.subdata(in: (d.startIndex + at)..<(d.startIndex + at + e.packed))
        var out: Data
        switch e.method {
        case 0:
            out = src
        case 8:
            out = Data(count: e.size + 1)
            let got = out.withUnsafeMutableBytes { o in
                src.withUnsafeBytes { s in
                    compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, e.size + 1, s.bindMemory(to: UInt8.self).baseAddress!, e.packed, nil, COMPRESSION_ZLIB)
                }
            }
            guard got == e.size else { throw broken }
            out.removeLast()
        default:
            throw ImportError("压缩包用的压缩方式不认识。请先解开再选文件夹。")
        }
        guard out.count == e.size, crc(out) == e.crc else { throw broken }
        return out
    }

    private static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    static func crc(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        d.withUnsafeBytes { b in for x in b { c = table[Int((c ^ UInt32(x)) & 0xFF)] ^ (c >> 8) } }
        return c ^ 0xFFFFFFFF
    }
}

/// 查过、量过、可以装的一只
struct CodexPet {
    static let cw = 192, ch = 208, cols = 8
    static let from = "codex"
    var name: String
    let sourceID: String
    let about: String
    let gridRows: Int            // 9、11 或 17
    let image: CGImage
    let look: String             // 像素的指纹：换了文件格式、改了名字也认得出是同一张
    let rows: [[String: Any]]
    let thumb: NSImage?
    let speed: Double            // 走路每秒多少素材像素

    var states: Set<String> { Set(rows.compactMap { $0["state"] as? String }) }
    /// 应用里的编号：看得懂的一段加原编号的指纹，不会撞，也不会带进怪字符
    var petID: String {
        let h = SHA256.hash(data: Data(sourceID.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return JobStore.petID(name: "gpt-" + String(sourceID.prefix(60)), suffix: h)
    }

    static let order = ["idle", "running-right", "running-left", "waving", "jumping", "failed", "waiting", "running", "review"]
    /// 每帧毫秒。4 帧的（17 行）取自 hatch-pet 的预览脚本；8 列的老格式那里没有，用常见值，待机按同一个放慢倍数（6 倍）。
    private static let four: [String: [Double]] = [
        "idle": [2010, 990, 1260, 2340], "running-right": [120, 120, 120, 120], "running-left": [120, 120, 120, 120], "waving": [140, 140, 140, 280],
        "jumping": [175, 175, 175, 315], "failed": [280, 280, 280, 380], "waiting": [225, 225, 225, 335], "running": [180, 180, 180, 280], "review": [225, 225, 225, 355]]
    private static let many: [String: (each: Double, last: Double)] = [
        "running-right": (120, 220), "running-left": (120, 220), "waving": (140, 280), "jumping": (140, 280), "failed": (140, 240),
        "waiting": (150, 260), "running": (120, 220), "review": (150, 280)]
    private static let manyIdle: [Double] = [1680, 660, 660, 840, 840, 1920]
    /// 待机、等你、干活是一直保持的状态，循环播；出错了停在最后一帧；其余播一次
    private static let play = ["idle": "loop", "running-right": "loop", "running-left": "loop", "waiting": "loop", "running": "loop", "failed": "hold"]

    private struct Box { var x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1, n = 0; var w: Int { x1 - x0 + 1 }; var h: Int { y1 - y0 + 1 } }

    static func make(_ p: CodexPackage) throws -> CodexPet {
        let b = [UInt8](p.image.prefix(16))
        let png = b.count >= 8 && Array(b[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let webp = b.count >= 12 && Array(b[0..<4]) == Array("RIFF".utf8) && Array(b[8..<12]) == Array("WEBP".utf8)
        guard png || webp else { throw ImportError("动作图不是 PNG 或 WebP 图片。") }
        // 系统的解码器碰到只有一半的图会照样给出上半张，所以先自己看文件完不完整
        guard whole(p.image, png: png) else { throw ImportError("动作图不完整或者坏了，可能没下载完。") }
        // 先只看文件头里的尺寸，对了才解码
        guard let src = CGImageSourceCreateWithData(p.image as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int else { throw ImportError("动作图坏了，打不开。") }
        guard w == cw * cols, [9, 11, 17].contains(where: { $0 * ch == h }) else {
            throw ImportError("动作图是 \(w)×\(h)，尺寸不对。GPT 宠物只有 1536×1872、1536×2288、1536×3536 三种。")
        }
        guard CGImageSourceGetCount(src) == 1 else { throw ImportError("动作图是一张动图，GPT 宠物的动作图应该是静止的。") }
        guard let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary), img.width == w, img.height == h,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let mem = ctx.data else { throw ImportError("动作图坏了，打不开。") }
        ctx.setBlendMode(.copy)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete else { throw ImportError("动作图不完整，可能没下载完。") }
        let px = mem.bindMemory(to: UInt8.self, capacity: w * h * 4)

        func box(_ r: Int, _ c: Int) -> Box {
            var o = Box()
            for y in 0..<ch {
                let line = px + ((r * ch + y) * w + c * cw) * 4
                for x in 0..<cw where line[x * 4 + 3] > 24 {
                    o.n += 1
                    if x < o.x0 { o.x0 = x }; if x > o.x1 { o.x1 = x }
                    if y < o.y0 { o.y0 = y }; if y > o.y1 { o.y1 = y }
                }
            }
            return o
        }
        let grid = h / ch
        var boxes: [String: [Box]] = [:]
        for (r, s) in order.enumerated() {
            // 从左数连着有画面的格子才是动作的帧。17 行的固定前 4 格；待机最多 6 格，后面单独的那格是中性注视，不是动画
            let most = grid == 17 ? 4 : (s == "idle" ? 6 : cols)
            var list: [Box] = []
            for c in 0..<most { let b = box(r, c); if b.n < 60 { break }; list.append(b) }
            boxes[s] = list
        }
        guard let idle = boxes["idle"], let first = idle.first else { throw ImportError("动作图里待机那一行（第 1 行）是空的，没法用。") }
        if boxes.values.joined().allSatisfy({ $0.n > cw * ch * 97 / 100 }) { throw ImportError("动作图的底不是透明的，放到桌面上会是一个方块。") }

        let floor = idle.map { $0.y1 }.max()! + 1
        let ax = Double(first.x0 + first.x1 + 1) / 2
        var rows: [[String: Any]] = [], speed = 0.0
        for (r, s) in order.enumerated() {
            guard let list = boxes[s], !list.isEmpty else { continue }
            let n = list.count
            var ms: [Double]
            if grid == 17 { ms = Array(four[s]!.prefix(n)) }
            else if s == "idle" { ms = Array(manyIdle.prefix(n)) }
            else { let t = many[s]!; ms = Array(repeating: t.each, count: n); ms[n - 1] = t.last }
            // 脚底线：这一行踩得最低的那一帧；和待机差很多（整行都在半空）时按待机的算
            let low = list.map { $0.y1 }.max()! + 1
            let foot = abs(low - floor) <= ch / 8 ? low : floor
            var row: [String: Any] = ["state": s, "row": r, "frames": n, "anchor": [ax, Double(foot)], "play": play[s] ?? "once"]
            if s == "running-right" || s == "running-left" {
                row["facing"] = s == "running-right" ? "right" : "left"
                // 走路整圈里每帧一样长：老格式最后一帧多停的那一下，平移时看着像卡了一下
                ms = Array(repeating: 120, count: n)
                let stride = stepLength(px, w, r, list)
                // 太快就把每帧放慢，不减步长：步长和画面对得上，脚才不打滑
                let total = ms.reduce(0, +) / 1000, v = stride / total
                if v > topSpeed { ms = ms.map { min(($0 * v / topSpeed).rounded(), 220) } }
                row["stridePx"] = (stride * 10).rounded() / 10
                speed = max(speed, stride / (ms.reduce(0, +) / 1000))
            }
            row["durations"] = ms
            rows.append(row)
        }
        guard let clean = ctx.makeImage() else { throw ImportError("动作图坏了，打不开。") }
        let look = SHA256.hash(data: Data(bytesNoCopy: mem, count: w * h * 4, deallocator: .none)).map { String(format: "%02x", $0) }.joined()
        let cut = clean.cropping(to: CGRect(x: 0, y: 0, width: cw, height: ch))
        return CodexPet(name: p.name, sourceID: p.id, about: p.about, gridRows: grid, image: clean, look: look, rows: rows,
                        thumb: cut.map { NSImage(cgImage: $0, size: NSSize(width: cw, height: ch)) }, speed: speed)
    }

    /// PNG：每一块的长度和校验都对，走得到结尾块。WebP：文件头写的长度没有超出文件
    private static func whole(_ d: Data, png: Bool) -> Bool {
        let b = [UInt8](d)
        guard png else { return b.count >= 12 && (Int(b[4]) | Int(b[5]) << 8 | Int(b[6]) << 16 | Int(b[7]) << 24) + 8 <= b.count }
        func be(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
        var i = 8
        while i + 12 <= b.count {
            let n = be(i)
            guard i + 12 + n <= b.count, Int(CodexSource.crc(d.subdata(in: (d.startIndex + i + 4)..<(d.startIndex + i + 8 + n)))) == be(i + 8 + n) else { return false }
            if b[i + 4] == 0x49, b[i + 5] == 0x45, b[i + 6] == 0x4E, b[i + 7] == 0x44 { return true }
            i += 12 + n
        }
        return false
    }

    private static let topSpeed = 170.0      // 素材像素每秒；默认大小下约每秒 120 点，自带的猫走路约 135

    /// 一圈走多远：两只脚各迈一步，一步约等于脚张得最开和收得最拢时贴地部分的宽度差。量不出来（没有脚、飘着的）按身宽的一半给
    private static func stepLength(_ px: UnsafeMutablePointer<UInt8>, _ w: Int, _ r: Int, _ list: [Box]) -> Double {
        var spans: [Double] = []
        for (c, b) in list.enumerated() {
            var lo = Int.max, hi = -1
            for y in max(b.y0, b.y1 - max(b.h * 8 / 100, 3))...b.y1 {
                let line = px + ((r * ch + y) * w + c * cw) * 4
                for x in b.x0...b.x1 where line[x * 4 + 3] > 24 { lo = min(lo, x); hi = max(hi, x) }
            }
            if hi >= lo { spans.append(Double(hi - lo + 1)) }
        }
        let body = Double(list.map { $0.w }.max() ?? cw)
        let open = (spans.max() ?? 0) - (spans.min() ?? 0)
        let step = open >= body * 0.08 ? open * 2 : body * 0.5
        return min(max(step, body * 0.35), body * 1.2)
    }

    func manifest() -> [String: Any] {
        ["format": "deskpets-1", "id": petID, "displayName": name, "description": about, "spritesheetPath": "sheet.png", "cell": [CodexPet.cw, CodexPet.ch], "columns": CodexPet.cols,
         "ambient": [String](), "rows": rows,
         "imported": ["from": CodexPet.from, "id": sourceID, "gridRows": gridRows, "look": look, "at": JobFile.now()] as [String: Any]]
    }

    /// 写成一个完整的素材文件夹
    func write(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("sheet.png")
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { throw ImportError("素材文件夹写不进去。") }
        CGImageDestinationAddImage(out, image, nil)
        guard CGImageDestinationFinalize(out) else { throw ImportError("素材文件夹写不进去，磁盘可能满了。") }
        try JobFile.writeJSON(manifest(), to: dir.appendingPathComponent("pet.json"))
    }
}

/// 素材文件夹里已经导入的那些（认 pet.json 里的 imported 标记；自己做的、自带的都没有这个标记）
struct ImportedPet {
    let id: String, name: String, sourceID: String, look: String, dir: URL

    static func at(_ dir: URL) -> ImportedPet? {
        guard (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true,
              let o = JobFile.readJSON(dir.appendingPathComponent("pet.json")), let m = o["imported"] as? [String: Any], m["from"] as? String == CodexPet.from,
              let id = o["id"] as? String, id == dir.lastPathComponent else { return nil }
        return ImportedPet(id: id, name: o["displayName"] as? String ?? id, sourceID: m["id"] as? String ?? "", look: m["look"] as? String ?? "", dir: dir)
    }
    static func all(in pets: URL) -> [ImportedPet] {
        ((try? FileManager.default.contentsOfDirectory(at: pets, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap(at)
    }
}

enum CodexInstall {
    /// 扔掉的东西去哪：平时进废纸篓；自测时放到素材文件夹旁边的 trashed/，不碰用户的废纸篓
    static func discard(_ dir: URL, beside pets: URL) throws {
        let fm = FileManager.default
        if ProcessInfo.processInfo.environment["CATPETS_DEBUG"] != "1", (try? fm.trashItem(at: dir, resultingItemURL: nil)) != nil { return }
        let bin = pets.deletingLastPathComponent().appendingPathComponent("trashed", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.moveItem(at: dir, to: bin.appendingPathComponent("\(dir.lastPathComponent)-\(UUID().uuidString.prefix(8))"))
    }

    /// 先在旁边写好、按应用真正的加载路子试过，再一次改名放进去。替换时旧的先挪开，放不进去就挪回来：任何一步失败，素材文件夹都和原来一样
    static func install(_ p: CodexPet, replacing old: [ImportedPet], pets: URL) throws {
        let fm = FileManager.default, side = pets.deletingLastPathComponent(), tag = "\(p.petID)-\(getpid())"
        let tmp = side.appendingPathComponent(".importing-\(tag)", isDirectory: true)
        try? fm.removeItem(at: tmp)
        defer { try? fm.removeItem(at: tmp) }
        do {
            try fm.createDirectory(at: pets, withIntermediateDirectories: true)
            try p.write(to: tmp)
        } catch let e as ImportError { throw e } catch { throw ImportError("素材文件夹写不进去，磁盘可能满了，或者没有权限。") }
        let bad = PackImport.validate(pack: tmp, expectID: p.petID)
        guard bad.isEmpty else { throw ImportError("转换后没通过检查：\(bad.joined(separator: "；"))") }
        var moved: [(from: URL, to: URL)] = []
        func undo() { for m in moved.reversed() { try? fm.moveItem(at: m.to, to: m.from) } }
        for (i, o) in old.enumerated() {
            let to = side.appendingPathComponent(".replaced-\(tag)-\(i)", isDirectory: true)
            do { try? fm.removeItem(at: to); try fm.moveItem(at: o.dir, to: to) } catch { undo(); throw ImportError("旧的那只挪不开，没有替换。") }
            moved.append((o.dir, to))
        }
        let dest = pets.appendingPathComponent(p.petID, isDirectory: true)
        guard !fm.fileExists(atPath: dest.path), rename(tmp.path, dest.path) == 0 else { undo(); throw ImportError("放不进素材文件夹，什么都没改。") }
        for m in moved { try? discard(m.to, beside: pets) }
    }
}
