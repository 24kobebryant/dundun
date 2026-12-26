import Foundation

/// 会话叫什么。来源先后：用户自己起的（custom-title、钩子的 session_title）> Claude Code 在跑的会话登记里的 name
/// > Claude 桌面应用登记里的 title > ai-title。后三样是没有公开说明的内部格式：读不到、变了样都当没有，不报错。
struct SessionNames: Equatable {
    var custom = "", running = "", desktop = "", ai = ""
    // 不是名字，是在 Claude 桌面应用里的编号（local_…），点气泡时用它打开这个会话：
    var host = ""        // 会话自己写着开在那边
    var desk = ""        // 自己没写，在那边的登记里查到的
}

enum SessionName {
    static func pick(_ n: SessionNames, folder: String = "", project: String = "") -> String {
        for raw in [n.custom, n.running, n.desktop, n.ai] { if let t = usable(raw, folder: folder), t != project { return t } }
        return ""
    }

    private static let generic = try! NSRegularExpression(pattern: "^(local session\\b.*|new (session|chat|conversation)|untitled( session)?|session|新会话|新对话|未命名(会话)?|无标题)$", options: [.caseInsensitive])

    /// 等于没说的不用：通用名、默认的“文件夹名-两三位十六进制”、一串 id、带绝对路径的
    static func usable(_ raw: String, folder: String = "") -> String? {
        if let c = raw.trimmingCharacters(in: .whitespaces).first, "/~".contains(c) { return nil }      // 名字就是一条路径
        let t = Words.show(raw, max: 80)
        if t.isEmpty || generic.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil || ProjectName.isNameless(t) { return nil }
        let dir = (folder as NSString).lastPathComponent
        if !dir.isEmpty, t.lowercased().hasPrefix(dir.lowercased() + "-") {
            let tail = t.dropFirst(dir.count + 1)
            if (2...3).contains(tail.count), tail.allSatisfy({ $0.isASCII && $0.isHexDigit }) { return nil }
        }
        return TaskTitle.safe(t)
    }

    // MARK: 两句话是不是一个意思

    private static let fill = try! NSRegularExpression(pattern: "，共 \\d+ 件$|\\(\\+\\d+ more\\)$|一下|一次|请|帮我|[的了把给在和与]|\\b(the|a|an|to|of|in|for|and)\\b", options: [.caseInsensitive])
    private static func plain(_ s: String) -> String {
        fill.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ").lowercased()
    }
    /// 主要的词：英文按词，中文按相邻两个字
    private static func terms(_ s: String) -> Set<String> {
        var out = Set<String>(), word = "", prev: Character?
        func end() { if !word.isEmpty { out.insert(word) }; word = "" }
        for c in plain(s) {
            let han = c.unicodeScalars.first.map { $0.value >= 0x2E80 && $0.value <= 0xFAFF } ?? false
            if han, c.isLetter {
                end()
                if let p = prev { out.insert(String([p, c])) }
                prev = c
            } else {
                prev = nil
                if c.isLetter || c.isNumber { word.append(c) } else { end() }
            }
        }
        end()
        return out
    }
    /// 去掉标点虚词后一个包含另一个，或者主要的词重合八成以上
    static func same(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> String { String(plain(s).filter { $0.isLetter || $0.isNumber }) }
        let x = key(a), y = key(b)
        if x.isEmpty || y.isEmpty { return false }
        if x == y || (min(x.count, y.count) >= 4 && (x.contains(y) || y.contains(x))) { return true }
        let p = terms(a), q = terms(b), n = min(p.count, q.count)
        return n >= 3 && Double(p.intersection(q).count) / Double(n) >= 0.8
    }
}

/// 一个会话的名字从哪几个文件读、读到哪了。只在 NameReader 的队列上用
final class NameBook {
    private var names = SessionNames()
    private var read: UInt64 = 0, started = false
    private var card = "", cardStamp = 0.0, dirStamp = 0.0
    private var desk = "", deskStamp = 0.0, deskAt = Date.distantPast

    private static let env = ProcessInfo.processInfo.environment
    private static var debug: Bool { env["CATPETS_DEBUG"] == "1" }
    /// 自测实例没指定目录就不读，绝不碰真的
    static let runningDir: String? = debug ? env["CATPETS_SESSIONS_DIR"] : (NSHomeDirectory() as NSString).appendingPathComponent(".claude/sessions")
    static let desktopDir: String? = debug ? env["CATPETS_DESKTOP_DIR"] : (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    static var opens = 0                 // 自测用：读过几次文件

    fileprivate static func stamp(_ p: String) -> Double? {
        var st = stat()
        guard lstat(p, &st) == 0, st.st_mode & S_IFMT == S_IFREG || st.st_mode & S_IFMT == S_IFDIR else { return nil }
        return Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
    }
    fileprivate static func json(_ p: String, max: Int) -> [String: Any]? {
        let fd = Darwin.open(p, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(), st.st_size > 0, st.st_size <= max else { return nil }
        opens += 1
        var buf = Data(count: Int(st.st_size))
        let got = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress, Int(st.st_size), 0) }
        return got > 0 ? (try? JSONSerialization.jsonObject(with: buf.prefix(got))) as? [String: Any] : nil
    }

    /// 看一遍变过的文件，返回现在知道的名字
    func look(sid: String, pid: Int32, folder: String, transcript: String) -> SessionNames {
        records(transcript)
        running(sid, pid)
        // 桌面应用的登记一份有几百 KB，前面的都没有像样的名字才看，而且最多十秒一次
        if SessionName.usable(names.custom, folder: folder) == nil, SessionName.usable(names.running, folder: folder) == nil, Date().timeIntervalSince(deskAt) > 10 { desktop(sid) }
        return names
    }

    /// 会话记录里的 custom-title、ai-title：第一次看开头和结尾，以后只看新写进去的那一段
    private func records(_ path: String) {
        guard !path.isEmpty, let fd = TranscriptTail.open(path) else { return }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > 0 else { return }
        let size = UInt64(st.st_size), tail = UInt64(TranscriptTail.maxBytes)
        if size == read { return }
        if size < read { read = 0; started = false }
        if !started, size > tail { scan(fd, 0, min(UInt64(SessionHead.maxBytes), size - tail)) }
        let from = started ? max(read, size > 4 * tail ? size - 4 * tail : 0) : (size > tail ? size - tail : 0)
        read = max(read, scan(fd, from, size - from))
        started = true
    }
    /// 返回看到哪：最后一行没写完就留给下一次
    @discardableResult
    private func scan(_ fd: Int32, _ from: UInt64, _ n: UInt64) -> UInt64 {
        var buf = Data(count: Int(n))
        let got = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress, Int(n), off_t(from)) }
        guard got > 0 else { return from }
        NameBook.opens += 1
        let d = buf.prefix(got)
        guard let end = d.lastIndex(of: 10) else { return from }
        for (kind, field) in [("custom-title", "customTitle"), ("ai-title", "aiTitle")] {
            let key = Data("\"\(kind)\"".utf8)
            var at = d.startIndex, value: String?
            while at < end, let r = d.range(of: key, in: at..<end) {
                let a = d[..<r.lowerBound].lastIndex(of: 10).map { $0 + 1 } ?? d.startIndex
                let b = d[r.upperBound...].firstIndex(of: 10) ?? end
                at = b
                if b - a < 8192, let o = (try? JSONSerialization.jsonObject(with: Data(d[a..<b]))) as? [String: Any], o["type"] as? String == kind, let v = o[field] as? String { value = v }
            }
            if let v = value { if kind == "ai-title" { names.ai = v } else { names.custom = v } }
        }
        return from + UInt64(end - d.startIndex) + 1
    }

    /// ~/.claude/sessions/<进程号>.json。对不上号时把这个小目录看一遍（目录变过才看）
    private func running(_ sid: String, _ pid: Int32) {
        guard let dir = NameBook.runningDir else { return }
        func take(_ p: String) -> Bool {
            guard let t = NameBook.stamp(p) else { return false }
            if p == card, t == cardStamp { return true }
            guard let o = NameBook.json(p, max: 256 * 1024), o["sessionId"] as? String == sid else { return false }
            card = p; cardStamp = t
            names.running = o["nameSource"] as? String == "derived" ? "" : (o["name"] as? String) ?? ""      // derived：没起名字时按文件夹自动编的
            names.host = (o["hostSessionId"] as? String) ?? ""
            return true
        }
        if !card.isEmpty, take(card) { return }
        if pid > 1, take("\(dir)/\(pid).json") { return }
        guard let t = NameBook.stamp(dir), t != dirStamp else { return }
        dirStamp = t
        for f in ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter({ $0.hasSuffix(".json") }).prefix(200) where take("\(dir)/\(f)") { return }
    }

    /// 桌面应用的登记：两层目录下的 local_….json。有编号就直接开那一份；没有就查总表
    private func desktop(_ sid: String) {
        guard let root = NameBook.desktopDir else { return }
        deskAt = Date()
        func take(_ p: String) -> Bool {
            guard let t = NameBook.stamp(p) else { return false }
            if p == desk, t == deskStamp { return true }
            guard let o = NameBook.json(p, max: 16 * 1024 * 1024), o["cliSessionId"] as? String == sid else { return false }
            desk = p; deskStamp = t
            names.desktop = (o["title"] as? String) ?? ""
            names.desk = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            return true
        }
        if !desk.isEmpty { _ = take(desk); return }
        let fm = FileManager.default
        let dirs = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).prefix(50).flatMap { a in ((try? fm.contentsOfDirectory(atPath: "\(root)/\(a)")) ?? []).prefix(50).map { "\(root)/\(a)/\($0)" } }
        if names.host.hasPrefix("local_"), !names.host.contains("/") { for d in dirs where take("\(d)/\(names.host).json") { return } }
        if let p = DeskIndex.find(sid, in: dirs) { _ = take(p) }
    }

    /// 桌面登记的总表：哪个会话在哪一份里。第一次全看一遍，以后只看变过的；只记会话编号、路径和修改时间。只在 NameReader 的队列上用
    enum DeskIndex {
        private static var files: [String: (stamp: Double, sid: String)] = [:], at = Date.distantPast
        private(set) static var last: [String: Any] = [:]        // 自测用：最近一次看了几份、花了多久

        static func find(_ sid: String, in dirs: [String]) -> String? {
            // 表里没有的，最多十秒重看一遍目录
            if newest(sid) == nil, Date().timeIntervalSince(at) > 10 { refresh(dirs) }
            return newest(sid)
        }
        private static func newest(_ sid: String) -> String? { files.filter { $0.value.sid == sid }.max { $0.value.stamp < $1.value.stamp }?.key }

        static func refresh(_ dirs: [String]) {
            let t0 = DispatchTime.now().uptimeNanoseconds
            var now: [String: (stamp: Double, sid: String)] = [:], read = 0
            for d in dirs {
                for f in (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [] where f.hasPrefix("local_") && f.hasSuffix(".json") {
                    let p = "\(d)/\(f)"
                    guard let t = NameBook.stamp(p) else { continue }
                    if let old = files[p], old.stamp == t { now[p] = old; continue }
                    read += 1
                    autoreleasepool { now[p] = (t, (NameBook.json(p, max: 16 * 1024 * 1024)?["cliSessionId"] as? String) ?? "") }
                }
            }
            files = now
            at = Date()
            last = ["files": now.count, "read": read, "ms": Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6]
        }
    }
}

enum NameReader { static let queue = DispatchQueue(label: "catpets.name", qos: .utility) }
