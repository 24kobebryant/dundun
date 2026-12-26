import Foundation

/// 开始做之前看一眼这台电脑上有什么：claude / codex 命令、python3、磁盘空间、制作工具（skill）。
/// 只看“有没有”和版本号：不读任何登录信息、密钥或配置文件。
struct Preflight {
    struct Tool {
        var path: String? = nil
        var version = ""
        var found: Bool { path != nil }
        /// 版本查不出来的不算旧
        func older(than v: String) -> Bool { found && !version.isEmpty && version.compare(v, options: .numeric) == .orderedAscending }
    }
    var claude = Tool()
    var codex = Tool()
    var python = Tool()
    var freeBytes: Int64 = -1          // -1 = 没查出来
    var skill: String? = nil
    var launcher: String? = nil
    /// 制作工具为什么用不了（空 = 能用）。按包里真实有的文件判断
    var skillProblem = ""
    /// 自测用的假 agent（CATPETS_TEST_AGENT=<可执行文件>）：按约定里的 other 启动
    var testAgent: String? = nil

    static let needBytes: Int64 = 2_000_000_000      // 工具约 305 MB，加上中间图和成品，留出这么多
    static let toolsText = "约 305 MB"
    /// 第一次用时要下载多少、装好占多少（实测：补帧工具的压缩包约 430 MB，解开只留用到的部分）
    static let firstUseText = "第一次用要下载约 430 MB，装好后占约 305 MB，要几分钟"
    /// 实测过一只写实的猫，约六小时
    static let timeText = "几个小时，可以开着过夜。"
    /// 应用只拦得住“没人动电脑就自动睡着”，拦不住合盖
    static let awakeText = "做的时候\(appDisplayName)不让电脑自动睡着（屏幕照常会关）。笔记本别合上盖子，最好插着电源。"

    /// 更早的 Claude Code 认不出 launch.sh 写的放行规则，制作工具一条命令都跑不了（2.0.76 实测；2.1.101 起可以）
    static let oldestClaude = "2.1.101"
    /// 更早的 Codex 还不会画图：0.121.0 里 image_generation 还关着，0.122.0 起默认打开（各版 codex features list 查的）
    static let oldestCodex = "0.122.0"
    var claudeTooOld: Bool { claude.older(than: Preflight.oldestClaude) }
    var codexTooOld: Bool { codex.older(than: Preflight.oldestCodex) }
    static let updateClaude = "claude update"
    /// 太旧的 Codex 怎么更新：看它装在哪里，就知道当初是怎么装的（那么旧的 Codex 还没有自己更新自己的命令）。认不出来的 command 是空的，不猜
    static func updateCodex(_ path: String) -> (how: String, command: String) {
        let at = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        // 命令自己占一行：接在句子后面写，换行会把 --cask 这样的词从中间断开
        func run(_ c: String) -> (how: String, command: String) { ("在终端里运行这句更新：\n\(c)", c) }
        if let r = at.range(of: ".app/Contents/") {
            let app = (String(at[..<r.lowerBound]) as NSString).lastPathComponent
            return ("它是 \(app) 应用里带的，更新 \(app) 就行", "")
        }
        if at.contains("/node_modules/@openai/codex/") {
            if at.contains("/.bun/") { return run("bun install -g @openai/codex@latest") }
            if at.contains("/pnpm/") { return run("pnpm add -g @openai/codex@latest") }
            return run("npm install -g @openai/codex@latest")
        }
        if at.contains("/Caskroom/codex/") { return run("brew upgrade --cask codex") }
        if at.contains("/Cellar/codex/") { return run("brew upgrade codex") }
        return ("用当初装它的办法更新；不记得了，就照 Codex 的官网再装一份，\(appDisplayName)会自己用新的那份", "")
    }

    var diskOK: Bool { freeBytes < 0 || freeBytes >= Preflight.needBytes }
    var hasAgent: Bool { agent() != nil }
    /// 本机有没有能画图的工具。Claude Code 自己不会画图；Codex 自带画图。
    /// 别的画图服务要密钥，应用不去看用户配没配，所以这里只认 Codex。
    var hasImageTool: Bool { codex.found && !codexTooOld || testAgent != nil }
    var toolsReady: Bool { skill != nil && launcher != nil && python.found }
    /// 能不能让 agent 开工（画图靠什么另说）
    var canRun: Bool { toolsReady && hasAgent && diskOK }

    /// 用哪个 agent 来做：launch.sh 认的名字、命令路径，和它要借来画图的 Codex（只有 Claude Code 要借）。prefer = 用户在下拉框里选的。太旧的不算
    func agent(prefer: String? = nil) -> (kind: String, bin: String, codex: String)? {
        if let t = testAgent { return ("other", t, "") }
        let c = codexTooOld ? nil : codex.path
        // 两个都有时默认 Codex：它自带画图，不用再借别的工具
        if let p = claude.path, !claudeTooOld, c == nil || prefer == "claude" { return ("claude", p, c ?? "") }
        guard let p = c else { return nil }
        return ("codex", p, "")
    }

    var freeText: String {
        guard freeBytes >= 0 else { return "没查出来" }
        let gb = Double(freeBytes) / 1_000_000_000
        return gb >= 10 ? String(format: "%.0f GB", gb) : String(format: "%.1f GB", gb)
    }

    // MARK: 查

    /// 在后台线程跑（要执行 --version）。paths 给出任务和工具环境放在哪个盘
    static func run(paths: JobPaths) -> Preflight {
        let env = ProcessInfo.processInfo.environment
        // 自测：整份结果由环境变量给（出图、走各种分支用），不看本机
        if let fake = env["CATPETS_PREFLIGHT_FAKE"], let d = fake.data(using: .utf8),
           let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            var p = Preflight()
            func tool(_ k: String) -> Tool {
                guard let v = o[k] as? String, !v.isEmpty else { return Tool() }
                let parts = v.components(separatedBy: "|")
                return Tool(path: parts[0], version: parts.count > 1 ? parts[1] : "")
            }
            p.claude = tool("claude"); p.codex = tool("codex"); p.python = tool("python3")
            p.freeBytes = (o["free"] as? NSNumber)?.int64Value ?? 80_000_000_000
            p.skill = (o["skill"] as? Bool) == false ? nil : (paths.skill?.path ?? "(示例)")
            p.skillProblem = (o["skill"] as? Bool) == false ? "这一版应用里没有带上制作工具" : (paths.skill == nil ? "" : SkillCheck.problem(paths.skill!))
            p.launcher = JobPaths.launchScript?.path ?? "(示例)"
            if let t = env["CATPETS_TEST_AGENT"], !t.isEmpty { p.testAgent = t }
            return p
        }
        var p = Preflight()
        p.claude = find("claude", atLeast: oldestClaude)
        p.codex = find("codex", atLeast: oldestCodex)
        p.python = findPython()
        p.skill = paths.skill?.path
        p.skillProblem = paths.skill.map { SkillCheck.problem($0) } ?? SkillCheck.missingText(paths)
        if !p.skillProblem.isEmpty { p.skill = nil }
        p.launcher = JobPaths.launchScript?.path
        if let t = env["CATPETS_TEST_AGENT"], !t.isEmpty, FileManager.default.isExecutableFile(atPath: t) { p.testAgent = t }
        var at = paths.base
        while !FileManager.default.fileExists(atPath: at.path), at.path != "/" { at = at.deletingLastPathComponent() }
        if let v = try? at.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]), let n = v.volumeAvailableCapacityForImportantUsage {
            p.freeBytes = n
        }
        return p
    }

    /// 常见的安装位置。应用从访达启动时拿不到终端里的 PATH，所以自己把常见的几处都看一遍
    private static func searchDirs() -> [String] {
        let home = NSHomeDirectory()
        var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += ["\(home)/.local/bin", "\(home)/.claude/local", "\(home)/bin", "/opt/homebrew/bin", "/usr/local/bin",
                 "\(home)/.npm-global/bin", "\(home)/.volta/bin", "\(home)/.bun/bin", "\(home)/.cargo/bin", "/usr/bin", "/bin"]
        // nvm / fnm 装的 node 全局命令
        for root in ["\(home)/.nvm/versions/node", "\(home)/.local/share/fnm/node-versions"] {
            for v in ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).sorted().reversed() {
                dirs.append("\(root)/\(v)/bin")
                dirs.append("\(root)/\(v)/installation/bin")
            }
        }
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// 先找到的那个够新就用它，太旧就接着找；都太旧，还给第一个
    private static func find(_ name: String, atLeast oldest: String) -> Tool {
        var dirs = searchDirs(), first = Tool(), seen = Set<String>()
        // ChatGPT 桌面应用里带的那份 codex（只看在不在和版本）
        if name == "codex" { dirs.append("/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin") }
        for d in dirs {
            let p = d + "/" + name
            guard FileManager.default.isExecutableFile(atPath: p), seen.insert(URL(fileURLWithPath: p).resolvingSymlinksInPath().path).inserted else { continue }
            let t = Tool(path: p, version: version(p))
            if !t.older(than: oldest) { return t }
            if !first.found { first = t }
        }
        return first
    }

    /// python3。/usr/bin/python3 在没装命令行工具的机器上只是个会弹“要安装开发者工具”的占位，
    /// 所以只有命令行工具或 Xcode 确实在的时候才用它，绝不去碰那个占位。
    private static func findPython() -> Tool {
        let fm = FileManager.default
        for d in searchDirs() where d != "/usr/bin" {
            let p = d + "/python3"
            if fm.isExecutableFile(atPath: p) { return Tool(path: p, version: version(p)) }
        }
        let real = ["/Library/Developer/CommandLineTools/usr/bin/python3", "/Applications/Xcode.app/Contents/Developer/usr/bin/python3"]
        if real.contains(where: { fm.isExecutableFile(atPath: $0) }), fm.isExecutableFile(atPath: "/usr/bin/python3") {
            return Tool(path: "/usr/bin/python3", version: version("/usr/bin/python3"))
        }
        return Tool()
    }

    /// `<命令> --version` 的第一行里的版本号；5 秒没回就算了
    private static func version(_ path: String) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["--version"]
        // npm 装的是一段 node 脚本，得在 PATH 里找到 node；从访达启动的应用 PATH 里没有
        p.environment = ProcessInfo.processInfo.environment.merging(["PATH": ([(path as NSString).deletingLastPathComponent] + searchDirs()).joined(separator: ":")]) { $1 }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let done = DispatchSemaphore(value: 0)
        var data = Data()
        DispatchQueue.global().async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + 5) == .timedOut {
            p.terminate()
            return ""
        }
        let text = String(data: data.prefix(400), encoding: .utf8) ?? ""
        if let r = text.range(of: "[0-9]+(\\.[0-9]+)+", options: .regularExpression) { return String(text[r]) }
        return ""
    }
}

/// “制作工具”（skill）是不是真的齐：不只看文件夹在不在，要有说明、安装脚本和每一步用到的脚本。
enum SkillCheck {
    /// 少了哪个都做不下去的文件
    static let required = ["SKILL.md", "scripts/setup.sh", "scripts/job.py", "scripts/gen_image.py", "scripts/make_prompt.py",
                           "scripts/build.py", "scripts/check_pack.py", "scripts/walk.py", "scripts/redraw.py", "scripts/review.py",
                           "scripts/walk_step.py", "scripts/walk_tune.py", "scripts/paw_candidates.py", "scripts/check_walk.py", "scripts/make_layout.py", "scripts/lib/core.py",
                           "references/actions-cat.json", "references/actions-dog.json"]
    static func missing(_ dir: URL) -> [String] {
        required.filter { f in
            let p = dir.appendingPathComponent(f).path
            guard let a = try? FileManager.default.attributesOfItem(atPath: p), let n = a[.size] as? NSNumber else { return true }
            return n.intValue == 0
        }
    }
    static func problem(_ dir: URL) -> String {
        // 自测用的假 skill 只有 job.py 和 setup.sh（CATPETS_SKILL 指过去的），不按整套查
        if ProcessInfo.processInfo.environment["CATPETS_SKILL"].map({ !$0.isEmpty && URL(fileURLWithPath: $0).standardizedFileURL == dir.standardizedFileURL }) ?? false { return "" }
        let m = missing(dir)
        return m.isEmpty ? "" : "应用里的制作工具不完整（少了 \(m.count) 个文件），请重新安装应用"
    }
    static func missingText(_ paths: JobPaths) -> String { "这一版应用里没有带上制作工具" }
    /// 这一份是哪一版（skill/VERSION 的第一个词，编应用时写进去的）；没有这个文件算“未标版本”
    static func version(_ dir: URL) -> String {
        let t = (try? String(contentsOf: dir.appendingPathComponent("VERSION"), encoding: .utf8)) ?? ""
        let v = t.split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init) ?? ""
        let ok = !v.isEmpty && v.count <= 40 && v.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_" } && !v.hasPrefix(".")
        return ok ? v : "unversioned"
    }
    /// 包里一共有多少个文件（预检上如实写）
    static func fileCount(_ dir: URL) -> Int {
        var n = 0
        if let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let u as URL in e where (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { n += 1 }
        }
        return n
    }
}
