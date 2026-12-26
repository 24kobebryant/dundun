import Foundation

/// 保留键顺序的 JSON：改 settings.json 时原有内容、键的先后一律不动（Foundation 自带的 JSON 读写会打乱顺序）。
/// 输出格式和 Python 的 json.dump(ensure_ascii=False, indent=2) 一致。
indirect enum OJSON: Equatable {
    case object([(String, OJSON)])
    case array([OJSON])
    case string(String)
    case number(String)        // 原样保留数字的写法
    case bool(Bool)
    case null

    static func == (a: OJSON, b: OJSON) -> Bool {
        switch (a, b) {
        case (.object(let x), .object(let y)): return x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        case (.array(let x), .array(let y)): return x == y
        case (.string(let x), .string(let y)): return x == y
        case (.number(let x), .number(let y)): return x == y
        case (.bool(let x), .bool(let y)): return x == y
        case (.null, .null): return true
        default: return false
        }
    }

    var object: [(String, OJSON)]? { if case .object(let o) = self { return o } else { return nil } }
    var array: [OJSON]? { if case .array(let a) = self { return a } else { return nil } }
    var string: String? { if case .string(let s) = self { return s } else { return nil } }
    subscript(key: String) -> OJSON? { object?.last { $0.0 == key }?.1 }

    /// 设一个键：已有就原位替换，没有就加在最后
    mutating func set(_ key: String, _ value: OJSON) {
        guard case .object(var o) = self else { return }
        if let i = o.firstIndex(where: { $0.0 == key }) { o[i].1 = value } else { o.append((key, value)) }
        self = .object(o)
    }
    mutating func remove(_ key: String) {
        guard case .object(var o) = self else { return }
        o.removeAll { $0.0 == key }
        self = .object(o)
    }

    // MARK: 读

    struct ParseError: Error { let message: String }

    static func parse(_ text: String) throws -> OJSON {
        var p = Parser(Array(text.unicodeScalars))
        p.skipWS()
        let v = try p.value()
        p.skipWS()
        if p.i < p.s.count { throw ParseError(message: "多余的内容，位置 \(p.i)") }
        return v
    }

    private struct Parser {
        let s: [Unicode.Scalar]
        var i = 0
        init(_ s: [Unicode.Scalar]) { self.s = s }
        mutating func skipWS() { while i < s.count, s[i] == " " || s[i] == "\n" || s[i] == "\t" || s[i] == "\r" { i += 1 } }
        func fail(_ m: String) -> ParseError { ParseError(message: "\(m)，位置 \(i)") }
        mutating func lit(_ w: String, _ v: OJSON) throws -> OJSON {
            let u = Array(w.unicodeScalars)
            guard i + u.count <= s.count, Array(s[i..<i + u.count]) == u else { throw fail("读不懂") }
            i += u.count
            return v
        }
        mutating func value() throws -> OJSON {
            guard i < s.count else { throw fail("内容不完整") }
            switch s[i] {
            case "{":
                i += 1
                var out: [(String, OJSON)] = []
                skipWS()
                if i < s.count, s[i] == "}" { i += 1; return .object(out) }
                while true {
                    skipWS()
                    guard i < s.count, s[i] == "\"" else { throw fail("这里应该是键名") }
                    let k = try str()
                    skipWS()
                    guard i < s.count, s[i] == ":" else { throw fail("缺冒号") }
                    i += 1
                    skipWS()
                    let v = try value()
                    // 同一个键写了两次：和 Python 一样，位置按第一次的，值按最后一次的
                    if let j = out.firstIndex(where: { $0.0 == k }) { out[j].1 = v } else { out.append((k, v)) }
                    skipWS()
                    guard i < s.count else { throw fail("对象没写完") }
                    if s[i] == "," { i += 1; continue }
                    if s[i] == "}" { i += 1; return .object(out) }
                    throw fail("缺逗号")
                }
            case "[":
                i += 1
                var out: [OJSON] = []
                skipWS()
                if i < s.count, s[i] == "]" { i += 1; return .array(out) }
                while true {
                    skipWS()
                    out.append(try value())
                    skipWS()
                    guard i < s.count else { throw fail("数组没写完") }
                    if s[i] == "," { i += 1; continue }
                    if s[i] == "]" { i += 1; return .array(out) }
                    throw fail("缺逗号")
                }
            case "\"": return .string(try str())
            case "t": return try lit("true", .bool(true))
            case "f": return try lit("false", .bool(false))
            case "n": return try lit("null", .null)
            default:
                let start = i
                while i < s.count, "+-0123456789.eE".unicodeScalars.contains(s[i]) { i += 1 }
                guard i > start else { throw fail("读不懂") }
                var t = String.UnicodeScalarView()
                t.append(contentsOf: s[start..<i])
                let raw = String(t)
                guard Double(raw) != nil else { throw fail("数字写得不对") }
                return .number(raw)
            }
        }
        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= s.count else { throw fail("\\u 不完整") }
            var t = String.UnicodeScalarView()
            t.append(contentsOf: s[i..<i + 4])
            guard let v = UInt32(String(t), radix: 16) else { throw fail("\\u 不对") }
            i += 4
            return v
        }
        mutating func str() throws -> String {
            i += 1
            var out = String.UnicodeScalarView()
            while true {
                guard i < s.count else { throw fail("字符串没写完") }
                let c = s[i]
                i += 1
                if c == "\"" { return String(out) }
                if c != "\\" { out.append(c); continue }
                guard i < s.count else { throw fail("字符串没写完") }
                let e = s[i]
                i += 1
                switch e {
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "/": out.append("/")
                case "b": out.append(Unicode.Scalar(8))
                case "f": out.append(Unicode.Scalar(12))
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                case "u":
                    var v = try hex4()
                    if (0xD800...0xDBFF).contains(v), i + 6 <= s.count, s[i] == "\\", s[i + 1] == "u" {
                        let save = i
                        i += 2
                        let lo = try hex4()
                        if (0xDC00...0xDFFF).contains(lo) { v = 0x10000 + ((v - 0xD800) << 10) + (lo - 0xDC00) } else { i = save }
                    }
                    out.append(Unicode.Scalar(v) ?? Unicode.Scalar(0xFFFD)!)
                default: throw fail("不认识的转义")
                }
            }
        }
    }

    // MARK: 写

    private static func quote(_ s: String) -> String {
        var o = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\"": o += "\\\""
            case "\\": o += "\\\\"
            case "\n": o += "\\n"
            case "\r": o += "\\r"
            case "\t": o += "\\t"
            case Unicode.Scalar(8): o += "\\b"
            case Unicode.Scalar(12): o += "\\f"
            default:
                if c.value < 0x20 { o += String(format: "\\u%04x", c.value) } else { o.unicodeScalars.append(c) }
            }
        }
        return o + "\""
    }

    func dump(indent: Int = 2, level: Int = 0) -> String {
        let pad = String(repeating: " ", count: indent * (level + 1)), end = String(repeating: " ", count: indent * level)
        switch self {
        case .object(let o):
            if o.isEmpty { return "{}" }
            return "{\n" + o.map { pad + OJSON.quote($0.0) + ": " + $0.1.dump(indent: indent, level: level + 1) }.joined(separator: ",\n") + "\n" + end + "}"
        case .array(let a):
            if a.isEmpty { return "[]" }
            return "[\n" + a.map { pad + $0.dump(indent: indent, level: level + 1) }.joined(separator: ",\n") + "\n" + end + "]"
        case .string(let s): return OJSON.quote(s)
        case .number(let n): return n
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        }
    }
}

/// 给 Claude Code 装上或卸掉联动钩子。行为和 tools/claude_hooks.py 逐项一致（那个脚本留作命令行工具和对照）：
/// - 只动 hooks 下面我们自己的条目（命令里带 catpets-claude-hook），重复安装会先清掉旧条目再加；
/// - 条目写成 command + args：Claude Code 直接启动编译好的钩子程序，不经 shell。以前的写法
///   （"…/catpets-claude-hook.sh" 模式，经 sh -c）照样认得、照样能用，status 会在末尾标 legacy，
///   再装一次就整批换成新写法；装进去的旧脚本留着不删，恢复备份后还能用；
/// - 新写法但还差后来加的那一项（MessageDisplay）时，status 末尾标 missing，再装一次就补上；
/// - 每次写之前先把原文件备份成 settings.json.catpets-backup-<时间>；
/// - 原有内容、键的顺序都保留；移除时只删我们加的条目。
/// 不依赖 /usr/bin/python3（没装命令行工具的机器上它会弹安装窗口）。
enum HooksInstaller {
    static let mark = "catpets-claude-hook"
    static let legacyScript = "catpets-claude-hook.sh"
    static let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
                         "PermissionRequest", "Notification", "Stop", "StopFailure", "Interrupt", "SessionEnd",
                         "MessageDisplay"]
    /// 后来才加的：缺它别的都照常用（气泡里少了 Claude 说到哪），状态仍算装好，末尾标 missing
    static let optionalEvents: Set<String> = ["MessageDisplay"]

    static var defaultSettings: String { (NSHomeDirectory() as NSString).appendingPathComponent(".claude/settings.json") }
    static var defaultSupport: String { (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/CatPets") }

    /// 钩子程序（编译版）从哪里拷：环境变量（对照测试）> 应用包里的那份
    static func programSource() -> String? {
        var c: [String] = []
        if let e = ProcessInfo.processInfo.environment["CATPETS_HOOK_BIN"], !e.isEmpty { c.append(e) }
        if let r = Bundle.main.resourcePath { c.append((r as NSString).appendingPathComponent(mark)) }
        return c.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// 一个事件对应的条目。Stop 只报状态（以前挂着等回复的那种不用了）
    private static func entry(_ hook: String, _ event: String, _ interactive: Bool) -> OJSON {
        func head(_ mode: String) -> [(String, OJSON)] {
            [("type", .string("command")), ("command", .string(hook)), ("args", .array([.string(mode)]))]
        }
        if interactive {
            if event == "PermissionRequest" { return .object(head("permission") + [("timeout", .number("630"))]) }
            if event == "PreToolUse" { return .object(head("pretool") + [("timeout", .number("5"))]) }
        }
        // Claude 每说一小段就来一次：后台跑，超时给得更短，不耽误会话
        return .object(head("event") + [("async", .bool(true)), ("timeout", .number(event == "MessageDisplay" ? "3" : "5"))])
    }

    /// 是不是以前的写法（没有 args，经 shell 启动脚本）
    private static func isLegacy(_ h: OJSON) -> Bool { h["args"]?.array == nil }

    private static func isOurs(_ h: OJSON) -> Bool {
        guard h.object != nil, let c = h["command"] else { return false }
        // 和脚本里的 str(command) 一样：不是字符串的命令也按它的字面看
        if let s = c.string { return s.contains(mark) }
        return c.dump().contains(mark)
    }

    /// Python 的真假：空对象、空数组、空字符串、0、false、null 都算假
    private static func truthy(_ v: OJSON?) -> Bool {
        switch v {
        case nil, .some(.null): return false
        case .some(.bool(let b)): return b
        case .some(.string(let s)): return !s.isEmpty
        case .some(.array(let a)): return !a.isEmpty
        case .some(.object(let o)): return !o.isEmpty
        case .some(.number(let n)): return (Double(n) ?? 1) != 0
        }
    }

    /// {事件: [我们的条目]}
    private static func ourEntries(_ data: OJSON) -> [(String, [OJSON])] {
        guard let hooks = data["hooks"]?.object else { return [] }
        var found: [(String, [OJSON])] = []
        for (ev, groups) in hooks {
            guard let gs = groups.array else { continue }
            var mine: [OJSON] = []
            for g in gs where g.object != nil {
                // 脚本里是 (g.get("hooks") or [])：不是数组的真值会在那边报错，这里当作没有
                for h in g["hooks"]?.array ?? [] where isOurs(h) { mine.append(h) }
            }
            if !mine.isEmpty { found.append((ev, mine)) }
        }
        return found
    }

    /// 删掉我们的条目，返回删了几条
    private static func strip(_ data: inout OJSON) -> Int {
        guard var hooks = data["hooks"], let pairs = hooks.object else { return 0 }
        var n = 0
        for (ev, groups) in pairs {
            guard let gs = groups.array else { continue }
            var kept: [OJSON] = []
            for var g in gs {
                if g.object != nil, let hs = g["hooks"]?.array {
                    let mine = hs.filter { isOurs($0) }
                    if !mine.isEmpty {
                        n += mine.count
                        let rest = hs.filter { !isOurs($0) }
                        if rest.isEmpty { continue }
                        g.set("hooks", .array(rest))
                    }
                }
                kept.append(g)
            }
            if kept.isEmpty { hooks.remove(ev) } else { hooks.set(ev, .array(kept)) }
        }
        if hooks.object?.isEmpty ?? false { data.remove("hooks") } else { data.set("hooks", hooks) }
        return n
    }

    private static func load(_ path: String) throws -> (OJSON, Bool) {
        guard FileManager.default.fileExists(atPath: path) else { return (.object([]), false) }
        guard let d = FileManager.default.contents(atPath: path), let text = String(data: d, encoding: .utf8) else {
            throw OJSON.ParseError(message: "不是 UTF-8 文本")
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (.object([]), true) }
        let v = try OJSON.parse(text)
        guard v.object != nil else { throw OJSON.ParseError(message: "settings.json 顶层不是对象") }
        return (v, true)
    }

    private static func write(_ path: String, _ data: OJSON, existed: Bool) throws -> String? {
        let fm = FileManager.default
        var backup: String? = nil
        if existed {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            let b = path + ".catpets-backup-" + f.string(from: Date())
            if fm.fileExists(atPath: b) { try fm.removeItem(atPath: b) }
            try fm.copyItem(atPath: path, toPath: b)
            backup = b
        }
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let tmp = path + ".catpets-tmp"
        try (data.dump() + "\n").data(using: .utf8)!.write(to: URL(fileURLWithPath: tmp))
        guard rename(tmp, path) == 0 else { throw OJSON.ParseError(message: "写不进 \(path)") }
        return backup
    }

    /// 返回 (退出码, 给人看的一行话)。command = install | uninstall | status
    static func run(_ command: String, notifyOnly: Bool = false, settings: String? = nil, support: String? = nil) -> (Int32, String) {
        let path = settings ?? defaultSettings
        let supportDir = support ?? defaultSupport
        let dest = (supportDir as NSString).appendingPathComponent(mark)
        var data: OJSON
        let existed: Bool
        do { (data, existed) = try load(path) } catch {
            let why = (error as? OJSON.ParseError)?.message ?? "\(error)"
            return (1, "settings.json 读不了，没有改动：\(why)")       // 读不懂就不碰
        }
        switch command {
        case "status":
            let mine = ourEntries(data)
            if mine.isEmpty { return (0, "not-installed") }
            let have = Set(mine.map { $0.0 }), lack = events.filter { !have.contains($0) }
            if !optionalEvents.isSuperset(of: lack) { return (0, "partial \(mine.count)") }
            let sync = mine.contains { $0.1.contains { !truthy($0["async"]) } }
            let legacy = mine.contains { $0.1.contains { isLegacy($0) } }
            return (0, "installed \(sync ? "interactive" : "notify") \(mine.count)\(legacy ? " legacy" : (lack.isEmpty ? "" : " missing"))")
        case "uninstall":
            let n = strip(&data)
            if n == 0 { return (0, "本来就没有装，没有改动。") }
            do {
                let backup = try write(path, data, existed: existed)
                for f in [dest, (supportDir as NSString).appendingPathComponent(legacyScript)] where FileManager.default.fileExists(atPath: f) {
                    try? FileManager.default.removeItem(atPath: f)
                }
                return (0, "已移除 \(n) 条。改之前的备份：\(backup ?? "None")")
            } catch { return (1, "没写成，没有改动：\(error)") }
        case "install":
            guard let src = programSource() else { return (1, "找不到钩子程序 \(mark)") }
            if let h = data["hooks"], h.object == nil { return (1, "settings.json 里的 hooks 不是对象，没有改动。") }
            for ev in events {
                if let v = data["hooks"]?[ev], v.array == nil { return (1, "hooks.\(ev) 不是数组，没有改动。") }
            }
            let fm = FileManager.default
            do {
                try fm.createDirectory(atPath: supportDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                chmod(supportDir, 0o700)
                let tmp = dest + ".tmp"
                if fm.fileExists(atPath: tmp) { try fm.removeItem(atPath: tmp) }
                guard let body = fm.contents(atPath: src) else { return (1, "找不到钩子程序 \(mark)") }
                try body.write(to: URL(fileURLWithPath: tmp))
                chmod(tmp, 0o755)
                guard rename(tmp, dest) == 0 else { return (1, "钩子程序拷不进 \(supportDir)") }
                _ = strip(&data)
                var hooks = data["hooks"] ?? .object([])
                let interactive = !notifyOnly
                for ev in events {
                    var list = hooks[ev]?.array ?? []
                    list.append(.object([("hooks", .array([entry(dest, ev, interactive)]))]))
                    if interactive, ev == "PreToolUse" {
                        // 状态通知另走一条后台的，不占用同步那条的时间
                        list.append(.object([("hooks", .array([entry(dest, ev, false)]))]))
                    }
                    hooks.set(ev, .array(list))
                }
                data.set("hooks", hooks)
                let backup = try write(path, data, existed: existed)
                return (0, "已加上 \(events.count) 个事件的钩子（\(interactive ? "含气泡批准、回复、停止" : "只有状态通知")）。改之前的备份：\(backup ?? "（原来没有这个文件）")")
            } catch { return (1, "没写成：\(error)") }
        default:
            return (2, "用法: --hooks install [--notify-only] | uninstall | status  [--settings <路径>] [--support-dir <目录>]")
        }
    }

    /// 命令行入口（对照测试用）：CatPets --hooks install|uninstall|status [--notify-only] [--settings P] [--support-dir D]
    static func cli(_ argv: [String]) -> Int32? {
        guard let i = argv.firstIndex(of: "--hooks"), i + 1 < argv.count else { return nil }
        func opt(_ name: String) -> String? {
            guard let j = argv.firstIndex(of: name), j + 1 < argv.count else { return nil }
            return argv[j + 1]
        }
        let (code, out) = run(argv[i + 1], notifyOnly: argv.contains("--notify-only"), settings: opt("--settings"), support: opt("--support-dir"))
        print(out)
        return code
    }
}
