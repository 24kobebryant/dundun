import Foundation

/// 气泡第一行写哪个项目。讨论串会话写 Claude 项目名（见 SessionHead）；别的会话按文件夹认。
/// 只看文件夹和 .git 在不在（worktree 的 .git 文件读开头一小段），不读别的内容。都在后台线程上做。
struct Project: Equatable {
    var key: String            // 真实身份：项目编号或路径。分组按它，不按显示的字
    var name: String
    var path = ""              // 文件夹的位置；Claude 项目没有
    var isClaude = false

    static func folder(_ path: String) -> Project { Project(key: "dir:" + path, name: (path as NSString).lastPathComponent, path: path) }
}

/// 认文件夹的规则。只在 ProjectFinder 的队列上用（缓存不加锁）
final class ProjectName {
    let home: String
    private let temps: [String]
    private let apps: Set<String>        // 装着的应用叫什么（小写）
    private var repoCache: [String: (String?, Date)] = [:]
    private var manyCache: [String: (Bool, Date)] = [:]
    private static let ttl: TimeInterval = 600

    init(home: String? = nil, temps: [String]? = nil, apps: Set<String>? = nil) {
        let env = ProcessInfo.processInfo.environment
        let fake = env["CATPETS_DEBUG"] == "1" ? env["CATPETS_HOME"] : nil          // 自测用假的主目录
        self.home = ProjectName.norm(home ?? fake ?? NSHomeDirectory())
        self.temps = temps ?? (["/tmp", "/private/tmp", "/var/folders", "/private/var/folders"] + [env["TMPDIR"] ?? ""].filter { $0.count > 1 }.map(ProjectName.norm))
        self.apps = apps ?? Set(["/Applications", NSHomeDirectory() + "/Applications"].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
            .filter { $0.hasSuffix(".app") }.map { $0.dropLast(4).lowercased() })
    }

    // MARK: 路径

    static func norm(_ p: String) -> String {
        var out: [Substring] = []
        for c in p.split(separator: "/") where c != "." { if c == ".." { _ = out.popLast() } else { out.append(c) } }
        return "/" + out.joined(separator: "/")
    }
    private static func up(_ p: String) -> String { (p as NSString).deletingLastPathComponent }
    private static func last(_ p: String) -> String { (p as NSString).lastPathComponent }
    static func under(_ p: String, _ base: String) -> Bool { base == "/" ? p != "/" : p.hasPrefix(base + "/") }
    private static func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue }

    func isTemp(_ p: String) -> Bool { temps.contains { p == $0 || ProjectName.under(p, $0) } }

    private static let shelves: Set<String> = ["workspace", "workspaces", "projects", "project", "code", "coding", "dev", "develop", "development", "developer",
                                               "src", "source", "sources", "repos", "repo", "repositories", "github", "gitlab", "git"]
    /// 只看位置和名字就知道是总文件夹：主目录、桌面、下载、文稿、磁盘根，主目录下的 Workspace、Projects 之类
    func isShelf(_ p: String) -> Bool {
        if p == "/" || p == "/Users" || p == "/Volumes" || p == home || ProjectName.up(p) == "/Volumes" { return true }
        let parent = ProjectName.up(p), name = ProjectName.last(p).lowercased()
        let mine = [home + "/Desktop", home + "/Downloads", home + "/Documents"]
        if mine.contains(p) { return true }
        return (parent == home || mine.contains(parent) || isAppDir(parent)) && ProjectName.shelves.contains(name)
    }
    /// 某个应用在主目录下给自己建的文件夹：~/orca 对 Orca.app
    private func isAppDir(_ p: String) -> Bool { ProjectName.up(p) == home && apps.contains(ProjectName.last(p).lowercased()) }
    private static let stock: Set<String> = ["home", "default", "main", "workspace", "playground", "scratch"]
    /// 应用自己建的默认文件夹（~/orca/projects/Home），不是谁起的项目名。别处叫 Home 的照写
    private func isAppStock(_ p: String) -> Bool {
        guard ProjectName.stock.contains(ProjectName.last(p).lowercased()) else { return false }
        let up = ProjectName.up(p)
        return isAppDir(up) || isAppDir(ProjectName.up(up))
    }

    /// 自己不是仓库、但直接装着两个以上仓库
    private func holdsRepos(_ p: String) -> Bool {
        if let (v, t) = manyCache[p], Date().timeIntervalSince(t) < ProjectName.ttl { return v }
        var n = 0
        for c in ((try? FileManager.default.contentsOfDirectory(atPath: p)) ?? []).prefix(500) where !c.hasPrefix(".") {
            if FileManager.default.fileExists(atPath: p + "/" + c + "/.git") { n += 1; if n >= 2 { break } }
        }
        if manyCache.count > 300 { manyCache.removeAll() }
        manyCache[p] = (n >= 2, Date())
        return n >= 2
    }

    /// 配置、应用数据这些地方不是项目（iCloud 云盘除外）
    private func isBackstage(_ p: String) -> Bool {
        for apps in ["/Applications", home + "/Applications"] where p == apps || ProjectName.under(p, apps) { return true }      // 装好的应用不是项目
        guard ProjectName.under(p, home) else { return false }
        let rest = p.dropFirst(home.count)
        if rest.contains("/.") { return true }
        return rest.hasPrefix("/Library/") && !rest.hasPrefix("/Library/Mobile Documents/")
    }

    // MARK: 名字等于没说

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func hit(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    private static let blank = rx("^(未命名文件夹|未命名|新建文件夹|untitled( folder)?|new folder)([ -]?\\d+)?$")
    private static let uuid = rx("^\\{?[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\\}?$")
    private static let digits = rx("^[\\d\\s._:,+年月日时分秒TZ-]+$")
    private static let mktemp = rx("^(te?mp|scratch)([._-].*)?$|^tmp(?=[a-z0-9_]*[0-9_])[a-z0-9_]{6,}$")
    /// 随机后缀前面剩下的这些词也等于没说：scratch-2026-12-23-948816、session-3fa9c1
    private static let empty: Set<String> = ["tmp", "temp", "scratch", "session", "run", "untitled", "new", "folder", "dir"]

    static func isNameless(_ raw: String) -> Bool {
        let n = raw.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespaces)
        if n.isEmpty || hit(blank, n) || hit(uuid, n) || hit(digits, n) || hit(mktemp, n) || isHex(n) { return true }
        let parts = n.lowercased().split(whereSeparator: { "-_. ".contains($0) }).map(String.init)
        return parts.count > 1 && parts.allSatisfy { empty.contains($0) || hit(digits, $0) || isHex($0) }
    }
    private static func isHex(_ s: String) -> Bool {
        guard s.count >= 6, s.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return false }
        return s.contains { $0.isNumber } || s.count >= 12                      // facade、decade 是词
    }

    // MARK: 仓库

    /// 最近的仓库根；worktree 换成原仓库。总文件夹自己就算有 .git 也不算
    func repo(_ start: String) -> String? {
        if let (r, t) = repoCache[start], Date().timeIntervalSince(t) < ProjectName.ttl { return r }
        var found: String?
        if let r = start.range(of: "/.claude/worktrees/") {
            let owner = String(start[..<r.lowerBound])
            if !owner.isEmpty, !isShelf(owner) { found = repo(owner) ?? owner }
        }
        var d = start
        for _ in 0..<40 where found == nil {
            if isShelf(d) { break }
            let git = d + "/.git"
            var dir: ObjCBool = false
            if FileManager.default.fileExists(atPath: git, isDirectory: &dir) { found = dir.boolValue ? d : ProjectName.original(d, git) }
            d = ProjectName.up(d)
        }
        if repoCache.count > 500 { repoCache.removeAll() }
        repoCache[start] = (found, Date())
        return found
    }

    /// .git 是文件：指向 …/worktrees/… 的是 worktree，写原仓库；子模块（…/modules/…）就是它自己
    private static func original(_ dir: String, _ git: String) -> String {
        guard let f = FileHandle(forReadingAtPath: git) else { return dir }
        defer { f.closeFile() }
        guard let s = String(data: f.readData(ofLength: 4096), encoding: .utf8), let line = s.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return dir }
        let raw = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
        let to = norm(raw.hasPrefix("/") ? raw : dir + "/" + raw)
        guard let r = to.range(of: "/worktrees/", options: .backwards) else { return dir }
        let store = String(to[..<r.lowerBound])
        if last(store).hasPrefix(".") { return up(store) }                       // 仓库/.git、仓库/.bare
        return store.hasSuffix(".git") ? String(store.dropLast(4)) : store       // 裸仓库 api.git
    }

    // MARK: 认

    /// 会话开在哪：认得出就是那个项目；nil = 总文件夹、临时目录、名字等于没说，要看它实际动哪里的文件
    func place(_ cwd: String) -> Project? {
        guard cwd.hasPrefix("/") else { return nil }
        let d = ProjectName.norm(cwd)
        if let r = repo(d) { return isTemp(r) || ProjectName.isNameless(ProjectName.last(r)) ? nil : .folder(r) }
        if isTemp(d) || isShelf(d) || isBackstage(d) || ProjectName.isNameless(ProjectName.last(d)) || isAppStock(d) || holdsRepos(d) { return nil }
        return .folder(d)
    }

    /// 动过的一个路径属于哪个项目：最近的仓库；没有仓库就取总文件夹下第一级。不算数的（临时文件、配置、系统目录）返回 nil
    func owner(_ raw: String, base: String) -> Project? {
        let p = ProjectName.norm(raw)
        if isTemp(p) || ProjectName.under(p, home + "/.claude") || ProjectName.under(p, home + "/.codex") { return nil }
        let dir = ProjectName.isDir(p) ? p : ProjectName.up(p)
        if let r = repo(dir) { return isTemp(r) || ProjectName.isNameless(ProjectName.last(r)) ? nil : .folder(r) }
        if isBackstage(p) { return nil }
        // 装着它的总文件夹里最里面的那一层
        var top: String?, d = ProjectName.up(p)
        let b = ProjectName.norm(base)
        while d != "/" {
            if isShelf(d) || (d == b && !isTemp(b)) { top = d; break }
            d = ProjectName.up(d)
        }
        guard let t = top, t != "/Users", t != "/Volumes", let first = p.dropFirst(t.count).split(separator: "/").first else { return nil }
        let sub = t + "/" + first
        guard !first.hasPrefix("."), sub != p || ProjectName.isDir(p), !isShelf(sub), !(t == home && first == "Library"), !ProjectName.isNameless(String(first)) else { return nil }
        return .folder(sub)
    }

    /// 一次工具调用动的是哪个项目。Bash 看 cd 和绝对路径；一次调用只算一票
    func owner(tool: String, input: [String: Any], cwd: String, base: String) -> Project? {
        switch tool {
        case "Read", "Edit", "MultiEdit", "Write", "NotebookEdit":
            guard let p = (input["file_path"] as? String) ?? (input["notebook_path"] as? String), let a = absolute(p, cwd) else { return nil }
            return owner(a, base: base)
        case "Bash":
            var here = cwd, votes: [Project] = []
            for words in CommandWords.parse((input["command"] as? String) ?? "") {
                if words[0] == "cd" || words[0] == "pushd" {
                    guard let to = words.dropFirst().first(where: { !$0.hasPrefix("-") }), let a = absolute(to, here) else { continue }
                    here = a
                    if let o = owner(a, base: base) { return o }
                    continue
                }
                for w in words {
                    let v = w.hasPrefix("-") ? String(w.drop { $0 != "=" }.dropFirst()) : w
                    guard v.hasPrefix("/") || v.hasPrefix("~/") || v.hasPrefix("$HOME/"), let a = absolute(v, here), let o = owner(a, base: base) else { continue }
                    votes.append(o)
                }
            }
            if votes.isEmpty { return ProjectName.norm(here) == ProjectName.norm(base) ? nil : owner(here, base: base) }
            return votes.max { a, b in votes.filter { $0 == a }.count < votes.filter { $0 == b }.count }
        default: return nil
        }
    }
    private func absolute(_ raw: String, _ cwd: String) -> String? {
        var p = raw
        if p == "~" || p == "$HOME" { p = home } else if p.hasPrefix("~/") { p = home + p.dropFirst(1) } else if p.hasPrefix("$HOME/") { p = home + p.dropFirst(5) }
        if let i = p.firstIndex(where: { "*?{[".contains($0) }) { p = String(p[..<i]); if !p.hasSuffix("/") { p = ProjectName.up(p) } }
        if p.isEmpty || p.contains("$") || p.contains("`") || p.contains("\n") { return nil }
        return ProjectName.norm(p.hasPrefix("/") ? p : cwd + "/" + p)
    }

    // MARK: 撞名

    /// 显示的字。只在给进来的这些（当前显示的会话）之间真的撞名时才加东西
    static func labels(_ items: [String: Project]) -> [String: String] {
        var out: [String: String] = [:]
        for (name, ids) in Dictionary(grouping: items.keys, by: { items[$0]!.name }) {
            let paths = Array(Set(ids.map { items[$0]! }.filter { !$0.isClaude }.map { $0.path }))
            let claude = ids.contains { items[$0]!.isClaude }
            for id in ids {
                let p = items[id]!
                if p.isClaude || (paths.count < 2 && !claude) { out[id] = name; continue }
                if paths.count < 2 { out[id] = name + "（文件夹）"; continue }
                // 带上一级；上一级也一样就再往上，直到和别的都不一样
                let mine = p.path.split(separator: "/")
                var k = 2
                while k < mine.count, paths.contains(where: { $0 != p.path && $0.split(separator: "/").suffix(k) == mine.suffix(k) }) { k += 1 }
                out[id] = mine.suffix(k).joined(separator: "/")
            }
        }
        return out
    }
}

/// 总文件夹里的会话在动哪个项目：最近 8 次过半才定；定了再换，要新的连续 8 次都占着过半，免得来回跳
struct ProjectFollow {
    static let window = 8
    private(set) var current: Project?
    private var recent: [Project] = []
    private var rival = "", streak = 0
    var isEmpty: Bool { recent.isEmpty }

    /// 返回 true = 换了
    mutating func add(_ p: Project) -> Bool {
        recent.append(p)
        if recent.count > ProjectFollow.window { recent.removeFirst() }
        guard let top = recent.first(where: { x in recent.filter { $0.key == x.key }.count * 2 > recent.count }) else { rival = ""; streak = 0; return false }
        guard let cur = current else { current = top; return true }
        if top.key == cur.key { rival = ""; streak = 0; return false }
        streak = top.key == rival ? streak + 1 : 1
        rival = top.key
        guard streak >= ProjectFollow.window else { return false }
        current = top
        rival = ""; streak = 0
        return true
    }
}

/// 所有认项目的读盘都排在这一条后台队列上
enum ProjectFinder {
    static let queue = DispatchQueue(label: "catpets.project", qos: .utility)
    private static let rules = ProjectName()

    static func place(_ cwd: String, _ done: @escaping (Project?) -> Void) {
        queue.async { let r = rules.place(cwd); DispatchQueue.main.async { done(r) } }
    }
    /// calls 按先后；返回同样顺序里认得出的那些
    static func owners(_ calls: [(tool: String, input: [String: Any], cwd: String)], base: String, _ done: @escaping ([Project]) -> Void) {
        queue.async {
            let r = calls.compactMap { rules.owner(tool: $0.tool, input: $0.input, cwd: $0.cwd, base: base) }
            DispatchQueue.main.async { if !r.isEmpty { done(r) } }
        }
    }
}
