import AppKit
import ImageIO
import UniformTypeIdentifiers

/// “照片变桌宠”任务文件夹（约定见 job-kit/JOB-FORMAT.md，格式 1）。
/// 应用只做约定里应用该做的事：写 request.json、photos/、answers/、inbox/、cancel、imported.json，读 status.json 和 run/。
/// 应用自己不上传照片，只把它们放在本机的任务文件夹里；制作时由用户自己的 agent 读取（会经它发给它的服务商）。
/// 日志里不写照片路径、文件名和内容。

enum JobError: Error, CustomStringConvertible {
    case message(String)
    var description: String { if case .message(let m) = self { return m } else { return "" } }
}

enum PhotoView: String, CaseIterable {
    case front, side, tail, face, other
    var label: String {
        switch self {
        case .front: return "正面全身"
        case .side: return "侧面全身"
        case .tail: return "背面和尾巴"
        case .face: return "脸部特写"
        case .other: return "其他"
        }
    }
    /// 算不算全身照：至少要有一张，不然量不出身材，做不了
    var wholeBody: Bool { self == .front || self == .side }
}

struct JobPaths {
    /// 任务、skill 环境都放在素材文件夹的旁边：默认就是 ~/Library/Application Support/CatPets/{pets,jobs,skill-env}
    let base: URL
    var pets: URL
    var jobs: URL { base.appendingPathComponent("jobs", isDirectory: true) }
    var skillEnv: URL { base.appendingPathComponent("skill-env", isDirectory: true) }
    init(petsDir: URL) {
        // 正在用应用包里自带的素材时（包里不能写）：任务和新宠物都放到资源库的默认位置
        if petsDir.path.hasPrefix(Bundle.main.bundlePath + "/") {
            base = HookServer.supportDir
            pets = base.appendingPathComponent("pets", isDirectory: true)
        } else {
            pets = petsDir
            base = petsDir.deletingLastPathComponent()
        }
    }
    func job(_ id: String) -> URL { jobs.appendingPathComponent(id, isDirectory: true) }

    /// skill 在哪：环境变量（自测）> 应用包里的一份 > 资源库里的一份。没有就是 nil，预检会如实说
    var skill: URL? {
        var c: [URL] = []
        if let e = ProcessInfo.processInfo.environment["CATPETS_SKILL"], !e.isEmpty { c.append(URL(fileURLWithPath: e)) }
        if let r = Bundle.main.resourceURL { c.append(r.appendingPathComponent("skill", isDirectory: true)) }
        c.append(base.appendingPathComponent("skill", isDirectory: true))
        return c.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("scripts/setup.sh").path) }
    }
    /// launch.sh：应用包里的一份；开发时用环境变量指到仓库里的 job-kit
    static var launchScript: URL? {
        var c: [URL] = []
        if let e = ProcessInfo.processInfo.environment["CATPETS_JOBKIT"], !e.isEmpty { c.append(URL(fileURLWithPath: e).appendingPathComponent("launch.sh")) }
        if let r = Bundle.main.resourceURL { c.append(r.appendingPathComponent("job-kit/launch.sh")) }
        return c.first { FileManager.default.fileExists(atPath: $0.path) }
    }
    /// 示例宠物
    static var samplePet: URL? {
        var c: [URL] = []
        if let e = ProcessInfo.processInfo.environment["CATPETS_SAMPLES"], !e.isEmpty { c.append(URL(fileURLWithPath: e)) }
        if let r = Bundle.main.resourceURL { c.append(r.appendingPathComponent("samples", isDirectory: true)) }
        for dir in c {
            let items = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
            if let p = items.first(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("pet.json").path) }) { return p }
        }
        return nil
    }
}

enum JobFile {
    static func now() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f.string(from: Date())
    }

    static func readJSON(_ url: URL) -> [String: Any]? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    /// 先写同目录的临时文件再改名：读的一方永远读到完整的一份
    static func writeJSON(_ obj: Any, to url: URL) throws {
        let d = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try writeAtomic(d, to: url)
    }
    static func writeAtomic(_ d: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tmp-\(getpid())")
        try d.write(to: tmp)
        guard rename(tmp.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw JobError.message("写不进 \(url.lastPathComponent)")
        }
    }

    /// 约定里的路径：相对任务文件夹，不许指到外面（连符号链接绕出去的也不行）。返回解析后的完整路径
    static func inside(_ root: URL, _ rel: Any?) -> URL? {
        guard let f = rel as? String, !f.isEmpty, !f.hasPrefix("/"), !f.split(separator: "/").contains("..") else { return nil }
        let full = root.appendingPathComponent(f).resolvingSymlinksInPath().path
        let base = root.resolvingSymlinksInPath().path
        guard full.hasPrefix(base + "/"), FileManager.default.fileExists(atPath: full) else { return nil }
        return URL(fileURLWithPath: full)
    }

    static func pidAlive(_ pid: Int) -> Bool { pid > 1 && (kill(pid_t(pid), 0) == 0 || errno == EPERM) }

    /// 这个进程还在，而且是 python（./do 起的脚本都是）。进程号会被系统再拿去给别人用，所以看一眼名字
    static func isPython(_ pid: Int) -> Bool {
        pid > 1 && (processPath(of: pid_t(pid)) as NSString).lastPathComponent.lowercased().hasPrefix("python")
    }
}

// MARK: 照片

enum PhotoImport {
    static let maxSide = 2048

    /// 把一张照片（HEIC / JPEG / PNG）转成 jpg：按拍摄方向摆正、最长边不超过 2048、不带任何元数据（位置、设备、时间都没有）。
    /// 只把像素重新编码写出去，所以原文件里的 EXIF / GPS / XMP 一样都带不过来。
    static func convert(_ src: URL, to dst: URL) throws {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw JobError.message("这张打不开，可能不是图片或者文件坏了")
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,        // 按方向摆正
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary), img.width >= 64, img.height >= 64 else {
            throw JobError.message("这张打不开，可能不是图片或者文件坏了")
        }
        // 画到一块不透明的白底上（PNG 的透明部分变白），顺带丢掉色彩配置以外的一切
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw JobError.message("内存不够，换一张小一点的") }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: img.width, height: img.height))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard let flat = ctx.makeImage() else { throw JobError.message("这张转不了") }
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).tmp")
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, "public.jpeg" as CFString, 1, nil) else { throw JobError.message("写不进任务文件夹") }
        CGImageDestinationAddImage(dest, flat, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(dest), rename(tmp.path, dst.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw JobError.message("写不进任务文件夹")
        }
    }

    /// 手动贴图拖回来的图：存成 PNG（保留透明），同样不带元数据
    static func convertPNG(_ src: URL, to dst: URL) throws {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let img = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            throw JobError.message("这张打不开，可能不是图片或者文件坏了")
        }
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).tmp")
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, "public.png" as CFString, 1, nil) else { throw JobError.message("写不进任务文件夹") }
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest), rename(tmp.path, dst.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw JobError.message("写不进任务文件夹")
        }
    }

    /// 自查：文件里还有没有位置、相机这类元数据块
    static func metadataLeft(_ url: URL) -> [String] {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] else { return ["读不了"] }
        var left: [String] = []
        for (k, name) in [(kCGImagePropertyGPSDictionary, "GPS"), (kCGImagePropertyExifDictionary, "EXIF"), (kCGImagePropertyTIFFDictionary, "TIFF"),
                          (kCGImagePropertyIPTCDictionary, "IPTC"), (kCGImagePropertyMakerAppleDictionary, "Apple")] {
            if let d = p[k] as? [CFString: Any], !d.isEmpty { left.append(name) }
        }
        if let o = p[kCGImagePropertyOrientation] as? Int, o != 1 { left.append("orientation=\(o)") }
        return left
    }
}

// MARK: 给用户看的动作名

/// 素材和 skill 里的内部名字（wave8、idle、running-left…）换成给用户看的中文。不认识的返回 nil，界面上写“第 N 张图”这类说法。
enum ActionNames {
    private static let table: [String: String] = [
        "idle": "待机", "wave": "打招呼", "waving": "打招呼", "work": "干活", "working": "干活", "running": "干活",
        "wait": "等你", "waiting": "等你", "review": "看一看", "jump": "做完了", "jumping": "做完了",
        "fail": "出错了", "failed": "出错了", "walk": "走路", "running-left": "走路", "running-right": "走路",
        "stretch": "伸懒腰", "roll": "打滚", "lie": "趴下", "lick": "舔毛", "pant": "喘气", "turn": "转身",
        "turn-to-side": "转身", "turn-to-sit": "转身坐下", "get-up": "起身", "look-back": "回头看", "blink": "眨眼",
        "slow-blink": "慢眨眼", "ear-left": "动耳朵", "ear-right": "动耳朵", "tilt": "歪头", "tail-tip": "甩尾巴尖", "lie-down": "趴下",
        "base": "定妆照", "base-front": "正面定妆照", "base-side": "侧面定妆照",
    ]
    static func known(_ raw: String) -> Bool { table[raw] != nil }
    /// 已经是中文动作名了
    static func isZh(_ s: String) -> Bool { table.values.contains(s) }
    static func zh(_ raw: String) -> String? {
        if let t = table[raw] { return t }
        // wave8、waveA8、base-front-2 这类：去掉末尾的编号和版本字母再查
        var k = raw
        while let c = k.last, c.isNumber || c == "-" || c == "_" { k.removeLast() }
        if let t = table[k] { return t }
        if let c = k.last, c.isUppercase { k.removeLast() }
        return table[k]
    }
    /// 一组名字各自显示成什么：重名的加“（第 2 版）”，不认识的写“第 N 张图”
    static func labels(_ raws: [String], unknown: (Int) -> String) -> [String] {
        var seen: [String: Int] = [:]
        return raws.enumerated().map { i, r in
            guard let z = zh(r) else { return unknown(i + 1) }
            seen[z, default: 0] += 1
            return seen[z]! > 1 ? "\(z)（第 \(seen[z]!) 版）" : z
        }
    }
}

/// 正在画哪一张。状态里那句话是 agent 自己写的，常常慢一张：在画“舔毛”，写的还是“看一看”；画好了，还写着“正在重画”。
/// 每张图动笔前，制作工具都在 status.json 的 image_log 里记一笔，这个不会晚。记完以后没人再写过别的，就按这一笔说；之后又写了的是它刚说的，照用。
enum Drawing {
    /// said：状态里那句话；labels：到现在画过的每一张叫什么；at：最后那张什么时候动笔；updated：状态什么时候写的；landed：最后那张画好了没有
    static func line(_ said: String, labels: [String], at: Date?, updated: Date?, landed: Bool) -> String {
        guard let label = labels.last, let it = name(label), let at = at, let up = updated, abs(up.timeIntervalSince(at)) <= 1 else { return said }
        if landed, !it.more { return it.title + "画好了，正在检查" }
        let again = labels.dropLast().contains(label)
        let drawing = ["在画", "在重画", "在补画", "重新画", "的重画"].contains { said.contains($0) }
        let redo = ["重画", "重新画"].contains { said.contains($0) }
        if drawing, it.also.contains(where: { said.contains($0) }), !it.not.contains(where: { said.contains($0) }), again || !redo { return said }
        return (again ? "正在重画" : "正在画") + it.title
    }

    /// title：给主人看的叫法；also：那句话里出现哪几个词，说的就是这一张；not：出现了就是在说别的；
    /// more：这个动作要一张接一张画好几张，画好一张不等于它画好了
    private static func name(_ label: String) -> (title: String, also: [String], not: [String], more: Bool)? {
        if label.hasPrefix("base-front") { return ("定妆照（正面）", ["定妆照", "正面"], ["侧面"], false) }
        if label.hasPrefix("base-side") { return ("定妆照（侧面）", ["定妆照", "侧面"], ["正面"], false) }
        guard let z = ActionNames.zh(label) ?? (ActionNames.isZh(label) ? label : nil), !z.hasSuffix("定妆照") else { return nil }
        switch z {
        case "趴下": return ("“打滚”", ["打滚", "躺下", "趴下"], [], true)         // 躺下那一组是打滚的前一半，动作单子上没有它
        case "喘气": return ("“喘气”", ["喘气", "吐舌头"], [], false)
        default: return ("“\(z)”", [z], [], z == "走路")
        }
    }
}

// MARK: 新建任务

struct JobDraft {
    var name = ""
    var species = "cat"            // cat / dog
    var style = "realistic"        // realistic / chibi
    var notes = ""
    var photos: [(file: URL, view: PhotoView?)] = []     // file 已经是任务暂存区里转好的 jpg

    enum Problem: Equatable { case noName, noPhotos, untagged, noWholeBody }
    /// 现在还不能开始的原因（空 = 可以开始）
    var blockers: [Problem] {
        var b: [Problem] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { b.append(.noName) }
        if photos.isEmpty { b.append(.noPhotos) }
        else if photos.contains(where: { $0.view == nil }) { b.append(.untagged) }
        else if !photos.contains(where: { $0.view?.wholeBody ?? false }) { b.append(.noWholeBody) }
        return b
    }
    /// 这次最多画几张图（写进 request.json 的 limits.max_images）
    var maxImages: Int { style == "chibi" ? 22 : 40 }
    /// 通常要画几张（JOB-FORMAT.md 里估的，还没有整套实测）
    var usualImages: Int { style == "chibi" ? 17 : 30 }
    /// 开始之前写的“大概几张、最多几张”
    var imagesText: String { "通常约 \(usualImages) 张，最多 \(maxImages) 张" }
    /// 一张全身照都没有时说的话：表单上和建任务时用同一句
    static let wholeBodyText = "至少要一张全身照，头、脚、尾巴都拍全。有的话，在那张下面选“正面全身”或“侧面全身”；没有就做不了。"
    /// 能开始，但要提醒：没有正面全身照
    var missingFront: Bool { !photos.isEmpty && !photos.contains { $0.view == .front } }
}

enum JobStore {
    static func newJobID() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date()) + "-" + String(format: "%04x", UInt32.random(in: 0...0xFFFF))
    }

    /// 宠物 id：只用 a-z 0-9 -，最多 40 个字符，带随机后缀（两只同名的不会撞）。中文名转成拼音
    static func petID(name: String, suffix: String) -> String {
        let m = NSMutableString(string: name)
        CFStringTransform(m, nil, kCFStringTransformToLatin, false)
        CFStringTransform(m, nil, kCFStringTransformStripDiacritics, false)
        var slug = ""
        for c in (m as String).lowercased().unicodeScalars {
            if ("a"..."z").contains(c) || ("0"..."9").contains(c) { slug.unicodeScalars.append(c) }
            else if c == "-" || c == "_" { slug += "-" }
        }
        while slug.hasPrefix("-") { slug.removeFirst() }
        slug = String(slug.prefix(30))
        while slug.hasSuffix("-") { slug.removeLast() }
        if slug.isEmpty { slug = "pet" }
        return slug + "-" + suffix
    }

    /// 建任务文件夹：photos/ 和 request.json。draft.photos 里的文件会被挪进去并改名成 1.jpg、2.jpg…
    static func create(_ draft: JobDraft, source: String, paths: JobPaths) throws -> URL {
        guard draft.blockers.isEmpty else { throw JobError.message(draft.blockers == [.noWholeBody] ? JobDraft.wholeBodyText : "还不能开始") }
        let id = newJobID()
        let dir = paths.job(id)
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("photos"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var list: [[String: Any]] = []
        for (i, p) in draft.photos.enumerated() {
            let rel = "photos/\(i + 1).jpg"
            try fm.copyItem(at: p.file, to: dir.appendingPathComponent(rel))
            list.append(["file": rel, "view": p.view!.rawValue])
        }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let req: [String: Any] = [
            "format": 1, "job_id": id, "created_at": JobFile.now(), "kind": "new",
            "pet": ["id": petID(name: name, suffix: String(id.suffix(4))), "name": name, "species": draft.species,
                    "notes": draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)],
            "style": draft.style, "photos": list,
            "images": ["source": source],
            "limits": ["max_images": draft.maxImages],
        ]
        try JobFile.writeJSON(req, to: dir.appendingPathComponent("request.json"))
        let bad = JobCheck.check(dir)
        if !bad.isEmpty {
            throw JobError.message("任务文件夹没通过自查：" + bad.joined(separator: "；"))
        }
        return dir
    }
}

// MARK: 自查（和 job-kit/check_job.py 同一套规则）

enum JobCheck {
    private static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil
    }
    private static func isInt(_ v: Any?) -> Bool {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return false }
        return !CFNumberIsFloatType(n)
    }

    static func check(_ d: URL) -> [String] {
        var bad: [String] = []
        let fm = FileManager.default
        func load(_ f: String, need: Bool = false) -> [String: Any]? {
            let p = d.appendingPathComponent(f)
            guard fm.fileExists(atPath: p.path) else { if need { bad.append(f + ": missing") }; return nil }
            guard let data = try? Data(contentsOf: p), let v = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
                bad.append(f + ": not JSON"); return nil
            }
            guard let o = v as? [String: Any] else { bad.append(f + ": not an object"); return nil }
            return o
        }
        func want(_ ok: Bool, _ msg: String) { if !ok { bad.append(msg) } }
        func fileOK(_ whereAt: String, _ f: Any?) {
            guard let s = f as? String, !s.hasPrefix("/"), !s.components(separatedBy: "/").contains("..") else {
                bad.append("\(whereAt): \(f ?? "nil") must be a path inside the job folder"); return
            }
            if !fm.fileExists(atPath: d.appendingPathComponent(s).path) { bad.append("\(whereAt): \(s) does not exist") }
        }

        let r = load("request.json", need: true) ?? [:]
        if !r.isEmpty {
            want((r["format"] as? Int) == 1 && isInt(r["format"]), "request: format must be 1")
            want((r["job_id"] as? String) == d.lastPathComponent, "request: job_id differs from the folder name")
            let p = r["pet"] as? [String: Any] ?? [:]
            want(matches(p["id"] as? String ?? "", "[a-z0-9][a-z0-9-]{0,39}"), "request: pet.id must be a-z 0-9 - (at most 40)")
            want(!((p["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "request: pet.name is empty")
            want(["cat", "dog"].contains(p["species"] as? String ?? ""), "request: pet.species must be cat or dog")
            want(["realistic", "chibi"].contains(r["style"] as? String ?? ""), "request: style must be realistic or chibi")
            let ph = r["photos"] as? [[String: Any]] ?? []
            want(!ph.isEmpty, "request: no photos")
            for x in ph {
                fileOK("request.photos", x["file"])
                let f = (x["file"] as? String ?? "").lowercased()
                want(f.hasSuffix(".jpg") || f.hasSuffix(".png"), "request: \(x["file"] ?? "nil") must be .jpg or .png")
                want(PhotoView(rawValue: x["view"] as? String ?? "") != nil, "request: photo view \(x["view"] ?? "nil")")
            }
            want(["auto", "agent", "codex", "openai", "gemini", "manual"].contains(((r["images"] as? [String: Any])?["source"] as? String) ?? ""), "request: images.source")
            want(isInt((r["limits"] as? [String: Any])?["max_images"]), "request: limits.max_images")
            if let data = try? JSONSerialization.data(withJSONObject: r), let text = String(data: data, encoding: .utf8) {
                want(text.range(of: "sk-[A-Za-z0-9_-]{16,}|AIza[0-9A-Za-z_-]{30,}", options: .regularExpression) == nil, "request: looks like it holds an API key")
            }
        }

        if let s = load("status.json") {
            let st = s["state"] as? String
            want((s["job_id"] as? String) == (r["job_id"] as? String), "status: job_id")
            want(["running", "needs_answer", "failed", "done", "cancelled"].contains(st ?? ""), "status: state \(st ?? "nil")")
            want(isInt(s["seq"]), "status: seq")
            want(!((s["message"] as? String) ?? "").isEmpty, "status: message is empty")
            want(matches(s["updated_at"] as? String ?? "", "\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ"), "status: updated_at")
            want(s.keys.contains("last_answer"), "status: last_answer is missing (null when nothing was answered)")
            let t = s["step"] as? [String: Any] ?? [:]
            if isInt(t["index"]), isInt(t["total"]), let i = t["index"] as? Int, let n = t["total"] as? Int { want(1 <= i && i <= n, "status: step") }
            else { bad.append("status: step") }
            let im = s["images"] as? [String: Any] ?? [:]
            if isInt(im["used"]), isInt(im["max"]), let u = im["used"] as? Int, let m = im["max"] as? Int { want(u <= m, "status: images") }
            else { bad.append("status: images") }
            let q = s["question"] as? [String: Any]
            want((q != nil && !(q!.isEmpty)) == (st == "needs_answer"), "status: question must be there exactly when state is needs_answer")
            if let q = q, !q.isEmpty {
                want(matches(q["id"] as? String ?? "", "[a-z0-9-]+"), "question: id")
                want(!((q["options"] as? [Any]) ?? []).isEmpty, "question: no options")
                for f in ((q["images"] as? [Any]) ?? []) + ((q["compare"] as? [Any]) ?? []) { fileOK("question", f) }
                for n in (q["needs"] as? [[String: Any]]) ?? [] {
                    for f in [n["prompt"] as Any] + ((n["refs"] as? [Any]) ?? []) { fileOK("question.needs", f) }
                }
            }
            let err = s["error"] as? [String: Any]
            want((err != nil && !(err!.isEmpty)) == (st == "failed"), "status: error must be there exactly when state is failed")
            if st == "done" {
                let res = s["result"] as? [String: Any] ?? [:]
                fileOK("result", res["pack"])
                let m = load(((res["pack"] as? String) ?? "") + "/pet.json", need: true) ?? [:]
                want((m["id"] as? String) == ((r["pet"] as? [String: Any])?["id"] as? String), "result: pack id differs from the request")
                let mi = res["missing"] as? [Any]
                want(mi != nil, "result: missing must be a list")
                for x in mi ?? [] {
                    let o = x as? [String: Any]
                    want(o != nil && ["state", "label", "why", "text"].allSatisfy { !((o![$0] as? String) ?? "").isEmpty }, "result.missing: \(x) needs state, label, why and text")
                }
                func names(_ v: Any?) -> Set<String> { Set(((v as? [Any]) ?? []).compactMap { $0 as? [String: Any] }.map { ($0["state"] as? String) ?? "" }) }
                want(names(res["missing"]) == names(m["missing"]), "result: missing differs from the pack's pet.json")
                let rv = res["review"] as? [String: Any] ?? [:]
                let flag = (rv["independent"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
                want(flag && !((rv["text"] as? String) ?? "").isEmpty, "result: review needs independent and text")
            }
        }

        let ad = d.appendingPathComponent("answers")
        for f in ((try? fm.contentsOfDirectory(atPath: ad.path)) ?? []).sorted() where f.hasSuffix(".json") {
            let a = load("answers/" + f) ?? [:]
            want((a["question_id"] as? String) == String(f.dropLast(5)), "answers/\(f): question_id")
            want(a["choice"] is String, "answers/\(f): choice")
        }
        return bad
    }
}

// MARK: 读任务现在怎样了

struct JobQuestion {
    struct Option { let id: String; let label: String; let wantsText: Bool }
    struct Need { let name: String; let prompt: URL?; let refs: [URL]; let saveAs: String; var present: Bool }
    let id: String
    let kind: String
    let text: String
    let options: [Option]
    let images: [URL]
    let compare: [URL]
    var needs: [Need]
}

/// 完成页说明成品有没有另外复查过：三种情况各固定一句，制作工具写的原话不照登
enum ReviewLine {
    static func of(_ independent: Bool?) -> String {
        switch independent {
        case true?: return "另一个没参与制作的 AI 检查过成品。"
        case false?: return "只有制作它的那个 AI 自己检查过，没有别的 AI 复查，你多看两眼。"
        case nil: return "没有写明成品是谁检查的，你多看两眼。"
        }
    }
    /// status.json 的 result 里写的是谁检查的。没写清楚就当没有独立检查。完成页和宠物信息共用
    static func read(_ result: [String: Any]) -> (independent: Bool, text: String) {
        guard let r = result["review"] as? [String: Any] else { return (false, of(nil)) }
        let v = r["independent"] as? Bool
        return (v ?? false, of(v))
    }
}

/// agent 开着，这一轮却已经结束、停在终端里等人说话，任务还没做完。怎么认出来的见 job-kit/JOB-FORMAT.md 的“开着，但是停了”
struct JobStop: Equatable {
    enum Why: String {
        case limit          // 额度用完，写着什么时候恢复
        case busy           // 一下子用得太多被限住了：不会自己接着做
        case login, billing, service, error
        case pressed        // 有人在终端里按停了它
        case said           // 说完话就停下了
        case silent         // 没有任何记录，只是太久没有动静
    }
    /// 额度用完以后到了哪一步
    enum Wait: String {
        case alone          // 恢复了 Claude Code 会自己接着做，先不用管
        case long           // 要等一天以上：它不会自己接着做，恢复以前去了也没用
        case over           // 恢复了，它却没有接着做：要用户去说一句
    }
    let why: Why
    var words = ""          // 出错时它最后写的那一行，比如额度什么时候恢复
    var at = Date.distantPast        // 什么时候停的
    var resets: Date? = nil          // 额度什么时候恢复；它没写、看不懂的都是 nil

    /// 它自己那一轮停下来了；太久没动静的只是猜的，不算
    var sure: Bool { why != .silent }
    /// 恢复要等一天以上。Claude Code 只在一天以内的才自己等着接着做，更久的会摆出几个选项让人挑（2.1.358 实测）
    var far: Bool { resets.map { $0.timeIntervalSince(at) > 24 * 3600 } ?? false }
    var wait: Wait? {
        guard why == .limit else { return nil }
        // 自己接着做的，恢复以后一分钟左右就动了；过了五分钟还没动，是在终端里按掉了，或者那一版还不会
        if let r = resets, Date() > r.addingTimeInterval(far ? 0 : 300) { return .over }
        return far ? .long : .alone
    }
    /// 过一会儿它自己会接着做，不用人管
    var goesOn: Bool { wait == .alone }
    /// 现在就要用户去一趟
    var needsYou: Bool { wait == nil || wait == .over }
    /// 界面上看得出差别的都在里面：变了就要重画
    var face: String { [why.rawValue, words, wait?.rawValue ?? "", resets.map { JobStop.when($0) } ?? ""].joined(separator: "|") }

    /// “今天 19:05”“明天 02:00”“12 月 26 日 02:17”，按这台电脑的时区
    static func when(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar(identifier: .gregorian), c = cal.dateComponents([.month, .day, .hour, .minute], from: d)
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? -1
        return (days == 0 ? "今天" : days == 1 ? "明天" : "\(c.month ?? 0) 月 \(c.day ?? 0) 日") + String(format: " %02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// 它写的“resets 7:05pm (Asia/Shanghai)”（一天以内）、“resets Dec 26, 2:17am (UTC)”是什么时候。at 是它说这句话的时候。看不懂就是 nil，不猜
    static func resetTime(_ words: String, after at: Date) -> Date? {
        let form = "\\bresets?\\s+(?:at\\s+)?(?:([a-z]{3})[a-z]*\\.?\\s+(\\d{1,2})(?:,\\s*(\\d{4}))?(?:,|\\s+at)?\\s+)?(\\d{1,2})(?::(\\d{2}))?\\s*([ap])m\\b(?:\\s*\\(([^)]+)\\))?"
        guard let re = try? NSRegularExpression(pattern: form, options: .caseInsensitive), let m = re.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)) else { return nil }
        func part(_ i: Int) -> String? { Range(m.range(at: i), in: words).map { String(words[$0]) } }
        var cal = Calendar(identifier: .gregorian)
        if let z = part(7) {
            guard let tz = TimeZone(identifier: z) ?? TimeZone(abbreviation: z) else { return nil }
            cal.timeZone = tz
        }
        guard let h12 = part(4).flatMap({ Int($0) }), (1...12).contains(h12), let minute = Int(part(5) ?? "0"), minute < 60 else { return nil }
        let hour = h12 % 12 + (part(6)?.lowercased() == "p" ? 12 : 0)
        guard let mon = part(1), let day = part(2).flatMap({ Int($0) }) else {
            // 只写了几点：它说这句话以后第一个到这个点的时候（往前让两分钟：它只写到分钟，可能刚好是现在）
            return cal.nextDate(after: at.addingTimeInterval(-120), matching: DateComponents(hour: hour, minute: minute, second: 0), matchingPolicy: .nextTime)
        }
        guard let i = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"].firstIndex(of: mon.lowercased()) else { return nil }
        let year = part(3).flatMap { Int($0) } ?? cal.component(.year, from: at)
        guard let d = cal.date(from: DateComponents(year: year, month: i + 1, day: day, hour: hour, minute: minute)) else { return nil }
        // 没写年份、算出来却是大半年以前：说的是明年（年底写 Jan 2）
        return part(3) == nil && d < at.addingTimeInterval(-180 * 86400) ? cal.date(byAdding: .year, value: 1, to: d) : d
    }

    /// run/turn.json 里写的是不是“停下了”（at 是它什么时候写的）。新的一轮开始、还有后台命令没跑完、别的事都是 nil
    static func parse(_ o: [String: Any], at: Date) -> JobStop? {
        guard o["agent_id"] == nil else { return nil }      // 停下的是它派出去的帮手（复查的那个），不是它
        let words = o["last_assistant_message"] as? String ?? ""
        switch o["hook_event_name"] as? String {
        case "Stop":
            let tasks = ((o["background_tasks"] as? [[String: Any]]) ?? []).filter { ($0["status"] as? String ?? "running") == "running" }
            return tasks.isEmpty && ((o["session_crons"] as? [Any]) ?? []).isEmpty ? JobStop(why: .said, at: at) : nil
        case "StopFailure":
            switch o["error"] as? String {
            case "rate_limit":
                guard words.range(of: "\\breset", options: [.regularExpression, .caseInsensitive]) != nil else { return JobStop(why: .busy, words: words, at: at) }
                return JobStop(why: .limit, words: words, at: at, resets: resetTime(words, after: at))
            case "authentication_failed", "oauth_org_not_allowed": return JobStop(why: .login, words: words, at: at)
            case "billing_error", "account_on_hold": return JobStop(why: .billing, words: words, at: at)
            case "server_error": return JobStop(why: .service, words: words, at: at)
            default: return JobStop(why: .error, words: words, at: at)
            }
        case "Interrupt": return JobStop(why: .pressed, at: at)
        default: break
        }
        // Codex 的 notify。起会话标题时也来一条，把我们给它的那句话包在别的话里；帮手停下也来一条，没有 client。都不算
        guard o["type"] as? String == "agent-turn-complete" else { return nil }
        let first = (o["input-messages"] as? [String])?.first ?? "", ours = first.contains(" and do the job in this folder (")
        return (ours ? first.hasPrefix("Read ") : o["client"] != nil) ? JobStop(why: .said, at: at) : nil
    }
}

struct JobSnapshot {
    enum Phase: Equatable {
        case starting                 // 还没有 status.json
        case running
        case needsAnswer
        case failed
        case done
        case cancelled
        case formatTooNew             // format 不是 1
    }
    enum Liveness: Equatable {
        case alive                    // agent 在跑
        case windowClosed             // agent.json 在、pid 没了：终端窗口被关了
        case setupFailed              // exit.json: setup_failed
        case agentEnded               // exit.json: agent_ended
        case unknown                  // run/ 里什么都没有：用户自己跑的，只能看 updated_at
    }
    var phase = Phase.starting
    var liveness = Liveness.unknown
    var seq = -1
    var message = ""
    var stepIndex = 0, stepTotal = 0
    var stepTitle = "", stepPhase = ""
    var subDone: Int? = nil, subTotal: Int? = nil
    var imagesUsed = 0, imagesMax = 0
    var question: JobQuestion? = nil
    var errorCode = "", errorMessage = "", errorDetail = ""
    var retryable = false
    var disliked = false              // 没做成，而且问像不像时主人最后答的是“不像”：多半要换照片；没说过不像的，是没画好
    var lastAnswer: String? = nil
    var listenerAlive = false
    var updatedAt: Date? = nil
    var setupLogTail = ""
    var toolsReady: Date? = nil       // 这次启动里 ./do 是什么时候写好的（工具好了、agent 接着起来）；没有 agent 在跑、还没写好都是 nil
    var resultPack: URL? = nil
    var resultStates: [String] = [], resultMissing: [ActionLack] = [], reviewText = "", reviewBy = "", reviewIndependent = true, resultNotes: [String] = []
    var packProblem = ""              // result.pack 指到了外面之类
    var imported = false
    var noWalk = false                // 还在做，但走路已经试完、没通过，这只不会走路了
    var cancelRequested = false
    var runAt: Date? = nil            // run/ 里的记录（agent.json 或 exit.json）是什么时候写的
    var say = ""                      // 用户自己开 agent 来做、它还没开始：要贴给它的那句话（工具准备好了才有）
    var lastFailure = ""              // 没做成以后又接着做、它还没写新状态：上一次没做成时说的那句话
    var stop: JobStop? = nil          // agent 开着却停在半路了
    var held: JobStop? = nil          // 窗口关了，而它最后是额度用完停下的（写着什么时候恢复的才算）

    /// agent 不在了、任务又没到头：显示“中断了”和“继续”
    var interrupted: Bool {
        guard phase == .running || phase == .needsAnswer || phase == .starting else { return false }
        if liveness == .windowClosed || liveness == .agentEnded { return true }
        return false
    }
    /// agent 起来了，却一直没跑它该跑的第一条命令（./do job start）：终端里多半有一句话在等用户，比如要不要信任这个文件夹、要先登录。
    /// 全新的任务看有没有 status.json；接着做的任务看这次启动以后 status.json 变过没有，多等一倍时间
    var quietAtStart: Bool {
        guard liveness == .alive, let t = toolsReady else { return false }
        let wait = JobSnapshot.startPatience, been = Date().timeIntervalSince(t)
        if phase == .starting { return been > wait }
        guard phase == .running || phase == .needsAnswer, let u = updatedAt else { return false }
        return u.timeIntervalSince1970 < t.timeIntervalSince1970.rounded(.down) && been > wait * 2
    }
    /// 额度还没恢复：恢复以前叫它接着做也没用，不催
    var heldUntil: Date? { held?.resets.flatMap { $0 > Date() ? $0 : nil } }
    var heldFace: String { held == nil ? "" : "held|" + (heldUntil.map { JobStop.when($0) } ?? "") }
    static let startPatience = patience("CATPETS_START_PATIENCE", 30)
    /// 一轮结束以后过这么久还没有新的一轮，才算停了
    static let stopPatience = patience("CATPETS_STOP_PATIENCE", 20)
    /// 没有任何记录时，这么久没有一点动静就请人去看一眼。实测两轮真跑：在动的时候最长隔 31 分钟（合成，现在它会报做到第几个）
    static let silentLimit = patience("CATPETS_SILENT_LIMIT", 45 * 60)
    private static func patience(_ key: String, _ normal: TimeInterval) -> TimeInterval { ProcessInfo.processInfo.environment[key].flatMap { Double($0) } ?? normal }

    /// 正在做最后一步：会另开一个 AI 复查，实测要十几分钟，中间没有新状态；查出毛病还会退回前面几步去修。都是正常的
    var finalCheck: Bool { phase == .running && stepTotal > 0 && stepIndex == stepTotal && !interrupted }
    /// 没有 run/ 记录（用户自己开的 agent）、又超过 15 分钟没更新：可能停了，请他去看一眼。有 agent 在跑时从不按“多久没更新”判断
    var looksStalled: Bool {
        guard liveness == .unknown, phase == .running, let u = updatedAt else { return false }
        return Date().timeIntervalSince(u) > 15 * 60
    }
}

final class Job {
    let dir: URL
    let request: [String: Any]
    init?(dir: URL) {
        guard let r = JobFile.readJSON(dir.appendingPathComponent("request.json")) else { return nil }
        self.dir = dir
        request = r
    }
    var id: String { dir.lastPathComponent }
    var pet: [String: Any] { request["pet"] as? [String: Any] ?? [:] }
    var petName: String { pet["name"] as? String ?? "宠物" }
    var petID: String { pet["id"] as? String ?? "" }
    var style: String { request["style"] as? String ?? "" }
    var source: String { (request["images"] as? [String: Any])?["source"] as? String ?? "auto" }
    var photoFiles: [URL] { ((request["photos"] as? [[String: Any]]) ?? []).compactMap { JobFile.inside(dir, $0["file"]) } }
    var isImported: Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent("imported.json").path) }
    private static let iso: ISO8601DateFormatter = ISO8601DateFormatter()

    private func written(_ file: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(file).path))?[.modificationDate] as? Date
    }
    /// agent 开着，是不是停在半路了
    private func stopped() -> JobStop? {
        // 这次起来以后还没用过 ./do 的，归 quietAtStart 管
        guard let up = written("run/agent.json"), let used = written("run/do.at"), used > up else { return nil }
        let who = (try? String(contentsOf: dir.appendingPathComponent("run/do.at"), encoding: .utf8))?.split(separator: " ").first.flatMap { Int($0) } ?? 0
        if JobFile.isPython(who) { return nil }      // 它起的脚本还在跑
        if let s = lastStop(after: used) { return Date().timeIntervalSince(s.at) > JobSnapshot.stopPatience ? s : nil }
        let last = [used, written("run/turn.json"), written("status.json")].compactMap { $0 }.max() ?? used
        guard Date().timeIntervalSince(last) > JobSnapshot.silentLimit else { return nil }
        // 三样都很久没动：再看它做东西的几个文件夹。文件多，一分钟最多看一遍
        if Date().timeIntervalSince(lookedAt) > min(60, JobSnapshot.silentLimit) { lookedAt = Date(); touched = newest() }
        return Date().timeIntervalSince(touched) > JobSnapshot.silentLimit ? JobStop(why: .silent) : nil
    }
    /// 上一次用 ./do（used）以后，run/turn.json 里写着它那一轮停了
    private func lastStop(after used: Date) -> JobStop? {
        guard let at = written("run/turn.json"), at > used, let o = JobFile.readJSON(dir.appendingPathComponent("run/turn.json")) else { return nil }
        return JobStop.parse(o, at: at)
    }
    private var lookedAt = Date.distantPast, touched = Date.distantPast
    /// work/、review/、out/ 里（往下看两层）最近一次有文件变动是什么时候
    private func newest() -> Date {
        var last = Date.distantPast
        for top in ["work", "review", "out"] {
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey]
            guard let e = FileManager.default.enumerator(at: dir.appendingPathComponent(top, isDirectory: true), includingPropertiesForKeys: Array(keys)) else { continue }
            while let u = e.nextObject() as? URL {
                guard let v = try? u.resourceValues(forKeys: keys) else { continue }
                if v.isDirectory == true, e.level >= 2 { e.skipDescendants() }
                if let d = v.contentModificationDate { last = max(last, d) }
            }
        }
        return last
    }

    /// run/ 里最近的那条记录是什么时候写的：agent 每次起来、退出都会换一条
    func runRecordAt() -> Date? { [written("run/agent.json"), written("run/exit.json")].compactMap { $0 }.max() }

    func read() -> JobSnapshot {
        var s = JobSnapshot()
        let fm = FileManager.default
        s.imported = isImported
        s.cancelRequested = fm.fileExists(atPath: dir.appendingPathComponent("cancel").path)
        // run/：agent 还在不在
        let run = dir.appendingPathComponent("run")
        let agent = JobFile.readJSON(run.appendingPathComponent("agent.json"))
        let exit = JobFile.readJSON(run.appendingPathComponent("exit.json"))
        if let a = agent, let pid = a["pid"] as? Int {
            s.liveness = JobFile.pidAlive(pid) ? .alive : .windowClosed
            // 上一次启动留下的 ./do 不算：要比这次启动的时间新（started_at 只精确到秒）
            if s.liveness == .alive, let at = (a["started_at"] as? String).flatMap({ Job.iso.date(from: $0) }),
               let made = (try? fm.attributesOfItem(atPath: dir.appendingPathComponent("do").path))?[.modificationDate] as? Date, made >= at { s.toolsReady = made }
        } else if let e = exit {
            s.liveness = (e["reason"] as? String) == "setup_failed" ? .setupFailed : .agentEnded
            if s.liveness == .setupFailed, let d = try? Data(contentsOf: run.appendingPathComponent("setup.log")), let t = String(data: d.suffix(4000), encoding: .utf8) {
                s.setupLogTail = t.split(separator: "\n").suffix(12).joined(separator: "\n")
            }
        }
        s.runAt = runRecordAt()
        if let l = JobFile.readJSON(run.appendingPathComponent("listener.json")), let pid = l["pid"] as? Int { s.listenerAlive = JobFile.pidAlive(pid) }

        guard let st = JobFile.readJSON(dir.appendingPathComponent("status.json")) else {
            if s.liveness == .unknown, let t = try? String(contentsOf: run.appendingPathComponent("say.txt"), encoding: .utf8) { s.say = t.trimmingCharacters(in: .whitespacesAndNewlines) }
            return s
        }
        if (st["format"] as? Int) != 1 { s.phase = .formatTooNew; return s }
        s.seq = st["seq"] as? Int ?? 0
        s.message = st["message"] as? String ?? ""
        switch st["state"] as? String {
        case "running": s.phase = .running
        case "needs_answer": s.phase = .needsAnswer
        case "failed": s.phase = .failed
        case "done": s.phase = .done
        case "cancelled": s.phase = .cancelled
        default: s.phase = .running
        }
        // 没做成以后点了“继续”：agent 又起来了，还没写新状态，status.json 里仍是上一次的“没做成”。这时已经在做了，不再摆着那一页
        if s.phase == .failed, s.liveness == .alive, let up = written("run/agent.json"), let said = written("status.json"), up > said {
            s.phase = .running
            s.lastFailure = s.message
            s.message = ""
        }
        if s.phase == .running || s.phase == .needsAnswer {
            if s.liveness == .alive { s.stop = stopped() }
            else if s.interrupted, let used = written("run/do.at"), let h = lastStop(after: used), h.resets != nil { s.held = h }
        }
        if let t = st["step"] as? [String: Any] {
            s.stepIndex = t["index"] as? Int ?? 0
            s.stepTotal = t["total"] as? Int ?? 0
            s.stepTitle = t["title"] as? String ?? ""
            s.stepPhase = t["phase"] as? String ?? ""
            if let sub = t["sub"] as? [String: Any] { s.subDone = sub["done"] as? Int; s.subTotal = sub["total"] as? Int }
        }
        if let im = st["images"] as? [String: Any] { s.imagesUsed = im["used"] as? Int ?? 0; s.imagesMax = im["max"] as? Int ?? 0 }
        if s.phase == .running { s.noWalk = walkGivenUp(s.stepPhase) }
        s.lastAnswer = st["last_answer"] as? String
        if let u = st["updated_at"] as? String { s.updatedAt = Job.iso.date(from: u) }
        if s.phase == .running, let log = st["image_log"] as? [[String: Any]], let last = log.last {
            let at = (last["at"] as? String).flatMap { Job.iso.date(from: $0) }, label = last["label"] as? String ?? ""
            s.message = Drawing.line(s.message, labels: log.map { $0["label"] as? String ?? "" }, at: at, updated: s.updatedAt, landed: at.map { drawn(label, since: $0) } ?? false)
        }
        if s.phase == .failed, let e = st["error"] as? [String: Any] {
            s.errorCode = e["code"] as? String ?? "internal"
            s.errorMessage = e["message"] as? String ?? ""
            s.errorDetail = e["detail"] as? String ?? ""
            s.retryable = e["retryable"] as? Bool ?? false
            s.disliked = saidUnlike()
        }
        if let q = st["question"] as? [String: Any], let qid = q["id"] as? String {
            let kind = q["kind"] as? String ?? "choice"
            let opts = ((q["options"] as? [[String: Any]]) ?? []).compactMap { o -> JobQuestion.Option? in
                guard let id = o["id"] as? String else { return nil }
                // 问像不像时，除了“像”都要有地方写哪里不像。agent 自己给选项时会忘了要这个框，这里补上，不然重画没有方向
                return .init(id: id, label: o["label"] as? String ?? id, wantsText: (o["text"] as? Bool ?? false) || (kind == "likeness" && id != "yes"))
            }
            // 路径一律自己再查一遍：指到任务文件夹外面的不显示
            // 拿主人自己的照片来问的（“照片里这是哪一侧”）归到“你的照片”那一栏，不说成是画出来的
            let shown = (q["images"] as? [Any]) ?? [], mine: (Any) -> Bool = { ($0 as? String)?.hasPrefix("photos/") ?? false }
            let imgs = shown.filter { !mine($0) }.compactMap { JobFile.inside(dir, $0) }
            let given = ((q["compare"] as? [Any]) ?? []).compactMap { JobFile.inside(dir, $0) }
            let cmp = shown.filter(mine).compactMap { JobFile.inside(dir, $0) }.filter { !given.contains($0) } + given
            let needs = ((q["needs"] as? [[String: Any]]) ?? []).compactMap { n -> JobQuestion.Need? in
                guard let name = n["name"] as? String, name.range(of: "^[A-Za-z0-9_-]{1,40}$", options: .regularExpression) != nil else { return nil }
                let save = "inbox/\(name).png"
                return .init(name: name, prompt: JobFile.inside(dir, n["prompt"]), refs: ((n["refs"] as? [Any]) ?? []).compactMap { JobFile.inside(dir, $0) },
                             saveAs: save, present: fm.fileExists(atPath: dir.appendingPathComponent(save).path))
            }
            s.question = JobQuestion(id: qid, kind: kind, text: q["text"] as? String ?? "", options: opts,
                                     images: imgs, compare: cmp, needs: needs)
        }
        if s.phase == .done, let res = st["result"] as? [String: Any] {
            s.resultStates = (res["states"] as? [String]) ?? []
            s.resultMissing = Lacks.parse(res["missing"])
            // 成品是谁检查的。不是独立检查时一定要让主人看到，没写话也要说
            (s.reviewIndependent, s.reviewText) = ReviewLine.read(res)
            if let r = res["review"] as? [String: Any] {
                // 改过以后只再看了重做的那几个动作时，制作工具把上一次是谁检查的接在后面
                s.reviewBy = Lacks.clean((r["by"] as? String ?? "").replacingOccurrences(of: "; the actions not built again: ", with: "；没重做的动作，上一次检查的是："), max: 120)
            }
            s.resultNotes = OwnerNotes.parse(res["notes"])
            if let p = JobFile.inside(dir, res["pack"]) { s.resultPack = p } else { s.packProblem = "成品包的位置不在任务文件夹里" }
        }
        return s
    }

    /// 这张图画好没有：制作工具把动作存成 work/grids/<名字>.png，定妆照存成 work/<名字>.png；重画时先把旧的那张挪走
    private func drawn(_ label: String, since at: Date) -> Bool {
        guard label.range(of: "^[A-Za-z0-9_-]{1,40}$", options: .regularExpression) != nil else { return false }
        return ["work/grids/\(label).png", "work/\(label).png"].contains { f in written(f).map { $0 >= at } ?? false }
    }

    /// 走路是不是已经不做了：状态里没有单独写，要到做完才列出来，这里提前认。已经过了画走路那一步才看。
    /// 最后检查时看刚打好的包里写没写缺走路；打包时看挑走路的记录：挑完了（ended），而最后一次检查还有毛病，或者根本没拼出来过。
    /// 哪个文件都没有、认不出来就当不知道，什么都不说
    private func walkGivenUp(_ phase: String) -> Bool {
        guard phase == "build" || phase == "verify", style != "chibi" else { return false }
        if phase == "verify", !petID.isEmpty, let m = JobFile.readJSON(dir.appendingPathComponent("out/\(petID)/pet.json")), m["rows"] is [Any] {
            return Lacks.parse(m["missing"]).contains { Lacks.key($0.state) == "walk" }
        }
        // 左右花纹不一样的，两边各挑一次；有一边没通过就整个不放
        let tried = ["walk", "walk-left", "walk-right"].map { dir.appendingPathComponent("work/\($0)") }.compactMap { d in JobFile.readJSON(d.appendingPathComponent("state.json")).map { (d, $0) } }
        guard !tried.isEmpty, tried.allSatisfy({ $0.1["ended"] as? Bool == true }) else { return false }
        return tried.contains { d, _ in (JobFile.readJSON(d.appendingPathComponent("check.json"))?["faults"] as? [Any]).map { !$0.isEmpty } ?? true }
    }

    /// 这两分钟里它做东西的文件夹还有没有新文件：字没换的时候，靠它知道没停。文件多，半分钟最多看一遍
    var writing: Bool {
        if Date().timeIntervalSince(lookedAt) > 30 { lookedAt = Date(); touched = newest() }
        return Date().timeIntervalSince(touched) < 120
    }

    /// 问像不像时，主人最后一次答的是不是“不像”。编号是 likeness-1、likeness-2……
    private func saidUnlike() -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("answers").path)) ?? []
        let last = names.compactMap { n -> Int? in n.hasPrefix("likeness-") && n.hasSuffix(".json") ? Int(n.dropFirst(9).dropLast(5)) : nil }.max()
        guard let n = last, let a = JobFile.readJSON(answerFile("likeness-\(n)")), let c = a["choice"] as? String else { return false }
        return c != "yes"
    }

    func answerFile(_ qid: String) -> URL { dir.appendingPathComponent("answers/\(qid).json") }
    func hasAnswer(_ qid: String) -> Bool { FileManager.default.fileExists(atPath: answerFile(qid).path) }

    /// 回答写了不改：已经有了就不再写
    func writeAnswer(_ qid: String, choice: String, text: String) throws {
        guard qid.range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil else { throw JobError.message("问题编号不对") }
        if hasAnswer(qid) { return }
        try JobFile.writeJSON(["format": 1, "question_id": qid, "choice": choice, "text": text, "at": JobFile.now()], to: answerFile(qid))
    }

    func requestCancel() {
        FileManager.default.createFile(atPath: dir.appendingPathComponent("cancel").path, contents: Data())
    }

    func markImported() throws {
        try JobFile.writeJSON(["pet_id": petID, "at": JobFile.now()], to: dir.appendingPathComponent("imported.json"))
    }
}

// MARK: 导入以后清 work/

/// 导入成功后只清中间文件。原图和记录留着：以后要补做、重做一个动作靠它们，不然得从头画。
/// 用户删任务时整个文件夹（连照片）进废纸篓，不在别处另留一份。
enum WorkFolder {
    static func keeps(_ name: String) -> Bool {
        ["grids", "archive", "pet.json", "log.md"].contains(name) || (name.hasPrefix("base-") && name.hasSuffix(".png"))
    }
    static func tidy(_ work: URL) {
        let fm = FileManager.default
        // 符号链接只当链接看，不跟进去：清的只能是任务文件夹自己里面的东西
        func isFolder(_ u: URL) -> Bool { (try? fm.attributesOfItem(atPath: u.path))?[.type] as? FileAttributeType == .typeDirectory }
        guard isFolder(work) else { return }
        for name in (try? fm.contentsOfDirectory(atPath: work.path)) ?? [] where !keeps(name) {
            let u = work.appendingPathComponent(name)
            // 走路那一份留下挑图和标脚的记录（walk/*.json），几百张中间帧不留
            if name == "walk" || name.hasPrefix("walk-"), isFolder(u) {
                for f in (try? fm.contentsOfDirectory(atPath: u.path)) ?? [] where !f.hasSuffix(".json") { try? fm.removeItem(at: u.appendingPathComponent(f)) }
            } else {
                try? fm.removeItem(at: u)
            }
        }
    }
}

// MARK: 成品包校验和导入

enum PackImport {
    static let maxSide = 16384
    static let maxFrames = 2000

    /// 上一次 validate 里每条问题对应的内部细节（动作的内部名、文件名），界面放在悬停提示里
    static var detail: [String: String] = [:]

    /// 校验成品包。返回给用户看的问题（空 = 通过）。给用户看的话里只用中文动作名
    static func validate(pack: URL, expectID: String) -> [String] {
        var bad: [String] = []
        detail = [:]
        func add(_ msg: String, _ inner: String = "") {
            bad.append(msg)
            if !inner.isEmpty { detail[msg] = inner }
        }
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: pack.appendingPathComponent("pet.json")),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ["成品包里没有能读的 pet.json"] }
        guard let m = try? JSONDecoder().decode(PetManifest.self, from: data) else { return ["pet.json 缺字段或格式不对"] }
        if m.id != expectID { add("成品包和这次任务要做的不是同一只（编号不一样）", "pet.json id: \(m.id)，任务要的: \(expectID)") }
        if !m.rows.contains(where: { $0.state == "idle" && $0.frames > 0 }) { add("没有待机动作", "缺 state = idle 的行") }
        if m.cell.count != 2 || m.columns < 1 { add("格子大小或列数不对") }
        let root = pack.resolvingSymlinksInPath().path
        var sizes: [String: (Int, Int)] = [:]
        func image(_ rel: String?, _ what: String) -> (Int, Int)? {
            guard let rel = rel else { return nil }
            if let s = sizes[rel] { return s }
            guard !rel.hasPrefix("/"), !rel.split(separator: "/").contains("..") else { add("\(what) 的图片路径指到了成品包外面", rel); return nil }
            let full = pack.appendingPathComponent(rel).resolvingSymlinksInPath().path
            guard full.hasPrefix(root + "/") else { add("\(what) 的图片路径指到了成品包外面", rel); return nil }
            guard fm.fileExists(atPath: full) else { add("\(what) 的图片不见了", rel); return nil }
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: full) as CFURL, nil),
                  let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else {
                add("\(what) 的图片打不开", rel); return nil
            }
            if w > maxSide || h > maxSide || w < 8 || h < 8 { add("\(what) 的图片尺寸不合理（\(w)×\(h)）", rel) }
            sizes[rel] = (w, h)
            return (w, h)
        }
        if m.rows.isEmpty { bad.append("一个动作都没有") }
        let shown = ActionNames.labels(m.rows.map { $0.state }, unknown: { "第 \($0) 个动作" })
        for (i, r) in m.rows.enumerated() {
            let known = ActionNames.zh(r.state) != nil
            let what = known ? "动作“\(shown[i])”" : shown[i]
            let inner = "state: \(r.state)"
            if r.frames < 1 || r.frames > maxFrames { add("\(what) 的帧数不合理（\(r.frames)）", inner); continue }
            let cell = (r.cell?.count == 2) ? r.cell! : m.cell
            let cols = r.columns ?? m.columns
            guard cell.count == 2, cell[0] >= 8, cell[1] >= 8, cell[0] <= 4096, cell[1] <= 4096, cols >= 1 else { add("\(what) 的格子大小不合理", inner); continue }
            let one = r.sheet ?? m.spritesheetPath
            guard let (w, h) = image(one, what) else { if let last = bad.last, detail[last] != nil { detail[last] = inner + "，" + (detail[last] ?? "") }; continue }
            _ = image(r.sheet != nil ? r.sheet2x : m.spritesheet2xPath, what + " 的 2 倍图")
            // 图集至少要放得下这一行说的帧数（1 倍图或 2 倍图都按 1 倍格子算）
            let f = max(1, Int((Double(w) / Double(cols * cell[0])).rounded()))
            let rowsNeeded = (r.row ?? 0) + (r.frames + cols - 1) / cols
            if cols * cell[0] * f > w + f || rowsNeeded * cell[1] * f > h + f { add("\(what) 说有 \(r.frames) 帧，图集放不下", inner) }
            if let d = r.durations, d.contains(where: { $0 < 0 || $0 > 600000 }) { add("\(what) 的帧时长不合理", inner) }
        }
        _ = raw
        // 最后按应用真正的加载路子试一遍
        if bad.isEmpty, Pet.load(dir: pack) == nil { bad.append("应用加载不了这个成品包") }
        return bad
    }

    /// 成品里要放进素材文件夹的图：只有 pet.json 列到的。去掉的动作的图、检查记录、预览这些应用用不到，留在任务文件夹里
    static func listed(_ pack: URL) -> [String] {
        guard let d = try? Data(contentsOf: pack.appendingPathComponent("pet.json")), let m = try? JSONDecoder().decode(PetManifest.self, from: d) else { return [] }
        let all: [String?] = [m.spritesheetPath, m.spritesheet2xPath] + m.rows.flatMap { [$0.sheet, $0.sheet2x] }
        var out: [String] = []
        for f in all.compactMap({ $0 }) where !out.contains(f) { out.append(f) }
        return out
    }

    /// 拷到 pets/ 旁边的临时名字，再改名进去。已经有同名文件夹时不覆盖，报错。
    static func install(pack: URL, id: String, petsDir: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: petsDir, withIntermediateDirectories: true)
        let dest = petsDir.appendingPathComponent(id, isDirectory: true)
        if fm.fileExists(atPath: dest.path) { throw JobError.message("素材文件夹里已经有一个叫 \(id) 的了") }
        let tmp = petsDir.deletingLastPathComponent().appendingPathComponent(".importing-\(id)-\(getpid())", isDirectory: true)
        try? fm.removeItem(at: tmp)
        do {
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            try fm.copyItem(at: pack.appendingPathComponent("pet.json"), to: tmp.appendingPathComponent("pet.json"))
            for f in listed(pack) {
                let to = tmp.appendingPathComponent(f)
                // 列了却没有的、指到包外面的不拷（校验时已经报过）；同一张图换个写法又列一次的只拷一份
                guard let from = JobFile.inside(pack, f), !fm.fileExists(atPath: to.path) else { continue }
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: from, to: to)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw JobError.message("拷不进素材文件夹，磁盘可能满了，或者没有权限")
        }
        guard rename(tmp.path, dest.path) == 0 else {
            try? fm.removeItem(at: tmp)
            throw JobError.message("放不进素材文件夹")
        }
        return dest
    }
}
