import AppKit

/// 手上这一个“照片变桌宠”任务：启动、盯进度、送回答、取消、中断后继续、做完后导入。
/// 同一时间只管一个任务。应用重启后从任务文件夹里把没做完的那个找回来。
final class JobCenter {
    enum AnswerHint: Equatable {
        case none
        case waiting            // 回答写好了，有人在听或者刚写不久：只等
        case sayContinue        // agent 还开着但等太久、这一轮已经结束了：请用户去终端说一句“继续”
        case relaunched         // 没人在听了，已经重新启动
    }
    enum LaunchResult: Equatable { case started, alreadyRunning, failed(String) }

    let petsDir: () -> URL
    var paths: JobPaths { JobPaths(petsDir: petsDir()) }
    private let prefs = Prefs.shared
    private let env = ProcessInfo.processInfo.environment
    private var timer: Timer?

    private(set) var job: Job?
    private(set) var snap = JobSnapshot()
    private(set) var hint = AnswerHint.none
    private(set) var importProblems: [String] = []
    private(set) var importedPet: String? = nil
    private(set) var launchError = ""
    /// 没做成那一页点了“继续”，可是没法替用户启动：它的窗口还开着（agent 说完一轮就停在那里等人说话），或者是用户自己开的
    private(set) var stillOpen = false
    /// 刚叫“终端”去打开，run/ 里还是上一次的样子。这一小会儿按“正在打开”显示，不留在旧的那一页
    var opening: Bool { openingAt != nil }
    private var openingAt: Date? = nil, openedFrom: Date? = nil       // 什么时候叫的、当时 run/ 里那条记录是什么时候写的
    private var lastFailure = ""          // 上一次没做成时说的那句话
    private var importTried = false
    private var pending: (qid: String, at: Date)? = nil
    private var relaunchedFor: String? = nil
    private var signature = "", shown = ""
    private var awake: NSObjectProtocol? = nil
    private var movedAt = Date()          // 最近一次有新动静
    private var sameFace = "", sameSince = Date()      // 窗口上写的正在做什么，从什么时候起没换过

    /// 界面要重画
    var onChange: (() -> Void)?
    /// 成品已经放进素材文件夹：让应用重新加载并把它放上桌面；返回是否真的加载到了
    var onInstalled: ((String) -> Bool)?

    /// 回答写好后，agent 还开着但一直没收：等多久才提示“去终端说一句继续”（约定是 2 分钟；自测里调短）
    private var patience: TimeInterval { env["CATPETS_ANSWER_PATIENCE"].flatMap { Double($0) } ?? 120 }
    /// 叫“终端”打开以后，这么久还没有动静就算没打开
    private var openPatience: TimeInterval { env["CATPETS_OPEN_PATIENCE"].flatMap { Double($0) } ?? 20 }
    private static let notOpened = "终端窗口一直没有打开，请再试一次。"

    init(petsDir: @escaping () -> URL) {
        self.petsDir = petsDir
    }

    // MARK: 现在在做的任务

    /// 气泡上那一行用的：还没到头的任务
    var active: Bool {
        guard job != nil else { return false }
        switch snap.phase {
        case .starting, .running, .needsAnswer: return true
        case .failed: return opening           // 点了“继续”，正在打开终端
        default: return false
        }
    }
    /// 现在这个问题用户答过了没有、agent 收到了没有（收到 = status.json 的 last_answer 变成了这个问题）
    var answered: Bool { snap.question.map { job?.hasAnswer($0.id) ?? false } ?? false }
    var answerReceived: Bool { snap.question.map { snap.lastAnswer == $0.id } ?? false }
    var needsYou: Bool { job != nil && (snap.phase == .needsAnswer && hint == .none && !answered || snap.interrupted && !opening && snap.heldUntil == nil || snap.quietAtStart || neverStarted || (halted?.needsYou ?? false)) }
    /// 它停在半路了，要说给用户听的。正在等用户回答的不算：那一页本来就在请他答；答完了它却早就不等了的，用“去终端说一句继续”那句（见 hint）
    var halted: JobStop? {
        guard !opening, let s = snap.stop else { return nil }
        if snap.phase == .running { return s }
        return snap.phase == .needsAnswer && answered && !answerReceived && s.why != .said && s.sure ? s : nil
    }
    /// 窗口上那句话已经几分钟没换了。两分钟以内、不在做、停着或者在等人的时候是 nil
    var sameMinutes: Int? {
        guard snap.phase == .running, !snap.interrupted, !opening, hint == .none, halted == nil, !snap.quietAtStart, !snap.looksStalled else { return nil }
        let m = Int(Date().timeIntervalSince(max(sameSince, snap.runAt ?? .distantPast)) / 60)
        return m >= 2 ? m : nil
    }
    /// 任务建好了，终端却没有打开：叫了没反应，写不进文件，或者应用刚好在那时候退出过。什么都还没做
    var neverStarted: Bool {
        guard job != nil, snap.phase == .starting, snap.liveness == .unknown, !opening, snap.say.isEmpty else { return false }
        return agentKind != "prepare" || !launchError.isEmpty       // 只做准备的那种不写 run/agent.json，没出错就当它在准备
    }
    /// 这个任务是谁在做：claude、codex、other；不知道是空的
    var agentKind: String { job.flatMap { savedAgent($0.id)?.kind } ?? "" }
    var stepLine: String {
        if snap.interrupted, !opening {
            if snap.held != nil { return snap.heldUntil.map { "额度用完了，\(JobStop.when($0)) 恢复" } ?? "额度恢复了，可以接着做" }
            return snap.phase == .starting ? "还没开始就退出了" : "中断了"
        }
        if snap.quietAtStart { return "等你去终端回答一句" }
        if neverStarted { return "终端没有打开" }
        if let h = halted {
            switch h.why {
            case .limit: return h.wait == .over ? "额度恢复了，还没接着做" : h.resets.map { "额度用完了，\(JobStop.when($0)) 恢复" } ?? "额度用完了，恢复后接着做"
            case .busy: return "被限住了，停下来了"
            case .login: return "登录失效，停下来了"
            case .billing: return "账号或账单有问题，停下来了"
            case .service: return "连不上服务，停下来了"
            case .error: return "出了错，停下来了"
            case .pressed: return "在终端里被按停了"
            case .said: return "停下来了，还没做完"
            case .silent: return "很久没有动静了"
            }
        }
        switch snap.phase {
        case .starting: return snap.say.isEmpty ? "正在启动" : "等你自己的 agent 开始做"
        case .needsAnswer:
            // last_answer 没变之前只说“等它收到”，变了才说“收到了”
            if answerReceived { return "收到了，接着做" }
            if hint == .sayContinue { return "等你去终端说一句“继续”" }
            return answered || hint != .none ? "回答写好了，等它收到…" : "等你看一眼"
        default:
            guard snap.stepTotal > 0 else { return "正在做" }
            return "第 \(snap.stepIndex) 步，共 \(snap.stepTotal) 步" + (snap.stepTitle.isEmpty ? "" : " · \(snap.stepTitle)")
        }
    }

    private var dismissed: Set<String> {
        get { Set(prefs.stringArray(forKey: "jobsDismissed") ?? []) }
        set { prefs.set(Array(newValue).sorted().suffix(200).map { $0 }, forKey: "jobsDismissed") }
    }
    /// 没做成、先放在一边的（用户点了“另做一只”）：什么都没删，第一页上能点回去
    private var aside: Set<String> {
        get { Set(prefs.stringArray(forKey: "jobsAside") ?? []) }
        set { prefs.set(Array(newValue).sorted().suffix(200).map { $0 }, forKey: "jobsAside") }
    }
    /// 没到头、还留着的那些，最近的在前，手上这个不算。不只是点过“另做一只”的：同时留着两个没做成的，窗口里先给看最近的，另一个也要列出来
    var asideJobs: [(job: Job, phase: JobSnapshot.Phase)] {
        let hidden = dismissed, names = (try? FileManager.default.contentsOfDirectory(atPath: paths.jobs.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && !hidden.contains($0) && $0 != job?.id }.sorted().reversed().compactMap { n -> (job: Job, phase: JobSnapshot.Phase)? in
            guard let j = Job(dir: paths.job(n)), !j.isImported else { return nil }
            let s = j.read()
            return s.phase == .cancelled || s.cancelRequested ? nil : (j, s.phase)
        }
    }

    /// 启动时：把没做完、没导入、没被收起的任务找回来（最新的一个）
    func restore() {
        let fm = FileManager.default
        sweepSkills()
        sweepStaging()
        let names = ((try? fm.contentsOfDirectory(atPath: paths.jobs.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        // 上次取消了、当时没停下来所以没扔掉的，这时再扔
        for n in names where fm.fileExists(atPath: paths.job(n).appendingPathComponent("cancel").path) { JobCenter.trashWhenQuiet(paths.job(n), tries: 0) }
        let gone = dismissed.union(aside)
        for n in names.reversed() where !gone.contains(n) {
            guard let j = Job(dir: paths.job(n)), !j.isImported else { continue }
            let s = j.read()
            if s.phase == .cancelled || s.cancelRequested { continue }
            adopt(j)
            return
        }
    }

    /// launching：接着马上就要叫“终端”去打开它
    func adopt(_ j: Job, launching: Bool = false) {
        job = j
        snap = j.read()
        hint = .none
        pending = nil
        relaunchedFor = nil
        importProblems = []
        importedPet = nil
        importTried = false
        launchError = ""
        stillOpen = false
        openingAt = launching ? Date() : nil
        openedFrom = nil
        lastFailure = ""
        signature = ""
        shown = ""
        movedAt = snap.updatedAt ?? Date()
        startTimer()
        tick()
    }

    /// 界面上点了“好”或“关闭”：这个任务不再显示（文件夹留着）
    func dismiss() {
        if let j = job { var d = dismissed; d.insert(j.id); dismissed = d }
        letGo()
    }

    /// “另做一只”：没做成的先放在一边，腾出地方做新的。文件夹原样留着。以前留下的也一起放，不然下次打开又先跳出来一个
    func setAside() {
        if let j = job { aside = aside.union(asideJobs.map { $0.job.id }).union([j.id]) }
        letGo()
    }

    /// 回到放在一边的那个
    func bringBack(_ id: String) {
        guard let j = Job(dir: paths.job(id)) else { return }
        var a = aside
        a.remove(id)
        aside = a
        adopt(j)
    }

    private func letGo() {
        job = nil
        snap = JobSnapshot()
        hint = .none
        stillOpen = false
        openingAt = nil
        timer?.invalidate()
        timer = nil
        keepAwake()
        onChange?()
    }

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: env["CATPETS_DEBUG"] == "1" ? 0.2 : 1.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: 启动

    private func savedAgent(_ id: String) -> (kind: String, bin: String, codex: String)? {
        guard let a = prefs.stringArray(forKey: "jobAgent." + id), a.count >= 2 else { return nil }
        return (a[0], a[1], a.count > 2 ? a[2] : "")
    }

    private static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// 第 2 步：写 run/start.command，用“终端”打开。已经有一个在跑就什么都不动。
    /// codex：Claude Code 要借来画图的那个 Codex，写进 CODEX_BIN 给制作工具，免得终端里先找到的是另一个太旧的，或者找不到
    @discardableResult
    func launch(kind: String, bin: String, codex: String = "") -> LaunchResult {
        guard let j = job else { return .failed("没有任务") }
        openingAt = nil
        let fm = FileManager.default
        let p = paths
        if let a = JobFile.readJSON(j.dir.appendingPathComponent("run/agent.json")), let pid = a["pid"] as? Int, JobFile.pidAlive(pid) {
            return .alreadyRunning
        }
        guard let launcher = JobPaths.launchScript else { launchError = "应用里缺启动脚本"; return .failed(launchError) }
        guard let bundled = p.skill else { launchError = "这一版应用里还没带制作工具"; return .failed(launchError) }
        let skill = pinnedSkill(job: j, current: bundled)
        prefs.set([kind, bin, codex], forKey: "jobAgent." + j.id)
        let run = j.dir.appendingPathComponent("run", isDirectory: true)
        let cmd = run.appendingPathComponent("start.command")
        // 从访达启动的应用和“终端”里的 PATH 不一样；这里不设 PATH，全用绝对路径
        let lend = codex.isEmpty ? "" : "export CODEX_BIN=" + JobCenter.quote(codex) + "\n"
        let line = (["exec", "/bin/sh", launcher.path, j.dir.path, skill.path, p.skillEnv.path, kind] + (kind == "prepare" ? [] : [bin])).map(JobCenter.quote).joined(separator: " ")
        do {
            try fm.createDirectory(at: run, withIntermediateDirectories: true)
            try ("#!/bin/sh\n# 蹲蹲写的：启动（或继续）这个任务。可以放心关掉这个窗口再从应用里点“继续”。\n" + lend + line + "\n").data(using: .utf8)!.write(to: cmd, options: .atomic)
            chmod(cmd.path, 0o755)
        } catch {
            launchError = "写不进任务文件夹"
            return .failed(launchError)
        }
        let proc = Process()
        if env["CATPETS_LAUNCH_DIRECT"] == "1" {
            // 自测：不弹终端，直接在后台跑同一个文件
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = [cmd.path]
            let log = run.appendingPathComponent("terminal.log")
            fm.createFile(atPath: log.path, contents: nil)
            if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); proc.standardOutput = h; proc.standardError = h }
            proc.standardInput = FileHandle.nullDevice
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-a", "Terminal", cmd.path]
        }
        let before = j.runRecordAt()
        do { try proc.run() } catch {
            launchError = "打不开终端"
            return .failed(launchError)
        }
        launchError = ""
        stillOpen = false
        if kind != "prepare" { openingAt = Date(); openedFrom = before }       // 只做准备的那种不写 run/agent.json，等不到
        movedAt = Date()
        startTimer()
        return .started
    }

    // MARK: 一个任务从头到尾用同一版制作工具

    /// 各版制作工具的存放处：任务文件夹旁边的 skills/<版本>/
    private var skillStore: URL { paths.base.appendingPathComponent("skills", isDirectory: true) }
    /// 只对应用包里带的那一份这样做；自测用 CATPETS_SKILL 指的假工具直接用（CATPETS_SKILL_PIN=1 时也照做，测这条路）
    private func pinsSkill(_ u: URL) -> Bool {
        if env["CATPETS_SKILL_PIN"] == "1" { return true }
        return u.standardizedFileURL.path.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path + "/")
    }
    /// 任务第一次启动时，把当时这一版制作工具拷一份到 skills/<版本>/，版本记在任务的 run/skill-version；
    /// 以后“继续”都用这一份。这样做到一半应用升级了，也不会前一半旧工具、后一半新工具。拷不成就直接用包里的。
    private func pinnedSkill(job j: Job, current: URL) -> URL {
        guard pinsSkill(current) else { return current }
        let fm = FileManager.default
        let rec = j.dir.appendingPathComponent("run/skill-version")
        func ready(_ u: URL) -> Bool { fm.fileExists(atPath: u.appendingPathComponent("scripts/setup.sh").path) }
        if let old = (try? String(contentsOf: rec, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !old.isEmpty, !old.contains("/"), !old.hasPrefix(".") {
            let u = skillStore.appendingPathComponent(old, isDirectory: true)
            if ready(u) { return u }
        }
        let ver = SkillCheck.version(current)
        let dst = skillStore.appendingPathComponent(ver, isDirectory: true)
        if !ready(dst) {
            let tmp = skillStore.appendingPathComponent(".copying-\(getpid())-\(ver)", isDirectory: true)
            try? fm.removeItem(at: tmp)
            do {
                try fm.createDirectory(at: skillStore, withIntermediateDirectories: true)
                try fm.copyItem(at: current, to: tmp)
                // 真正拿来跑的是这一份：文件设成只读，免得做的过程中被改掉（应用包里的要能写，不然用户解除系统拦截时会报一串错）
                let files = fm.enumerator(at: tmp, includingPropertiesForKeys: [.isRegularFileKey])?.compactMap { $0 as? URL } ?? []
                for f in files where (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                    try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: f.path)
                }
                try? fm.removeItem(at: dst)
                try fm.moveItem(at: tmp, to: dst)
            } catch {
                try? fm.removeItem(at: tmp)
                NSLog("CatPets: 制作工具 %@ 没拷成，这次直接用应用包里的", ver)
                return current
            }
        }
        try? fm.createDirectory(at: rec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JobFile.writeAtomic(Data((ver + "\n").utf8), to: rec)
        NSLog("CatPets: 任务 %@ 用制作工具 %@", j.id, ver)
        return dst
    }
    /// 这个任务用的是哪一版（预检的详情里写）
    func skillVersion(of j: Job) -> String? {
        (try? String(contentsOf: j.dir.appendingPathComponent("run/skill-version"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// 清掉没有任务再用的旧版：留现在这一版，和还没做完、没取消的任务记着的那些版
    func sweepSkills() {
        let fm = FileManager.default
        guard let have = try? fm.contentsOfDirectory(atPath: skillStore.path), !have.isEmpty else { return }
        var keep: Set<String> = []
        if let cur = paths.skill { keep.insert(SkillCheck.version(cur)) }
        for n in (try? fm.contentsOfDirectory(atPath: paths.jobs.path)) ?? [] where !n.hasPrefix(".") {
            guard let j = Job(dir: paths.job(n)), let v = skillVersion(of: j), !v.isEmpty else { continue }
            let s = j.read()
            if s.phase == .done || s.phase == .cancelled || s.cancelRequested { continue }
            keep.insert(v)
        }
        for n in have where !keep.contains(n) {
            let u = skillStore.appendingPathComponent(n, isDirectory: true)
            guard n.hasPrefix(".copying-") || fm.fileExists(atPath: u.appendingPathComponent("scripts/setup.sh").path) else { continue }
            try? fm.removeItem(at: u)
            NSLog("CatPets: 清掉了没有任务再用的制作工具 %@", n)
        }
    }

    /// 填表填到一半就退出了应用：暂存的照片没人删，下次启动时清掉。名字里有当时的进程号，那个进程还在（另开着一份应用）的不动
    private func sweepStaging() {
        let fm = FileManager.default, head = ".staging-"
        for n in (try? fm.contentsOfDirectory(atPath: paths.jobs.path)) ?? [] where n.hasPrefix(head) {
            guard let pid = Int(n.dropFirst(head.count).prefix { $0.isNumber }), pid == Int(getpid()) || !JobFile.pidAlive(pid) else { continue }
            try? fm.removeItem(at: paths.jobs.appendingPathComponent(n))
        }
    }

    /// “继续”：用上次那个 agent 再走一次第 2 步
    @discardableResult
    func resume() -> LaunchResult {
        guard let j = job else { return .failed("没有任务") }
        if snap.phase == .failed, agentKind == "prepare" {       // 是用户自己开的，只能请他去说一句
            stillOpen = true
            onChange?()
            return .alreadyRunning
        }
        if let a = savedAgent(j.id), FileManager.default.isExecutableFile(atPath: a.bin) || a.kind == "prepare" {
            let r = launch(kind: a.kind, bin: a.bin, codex: a.codex)
            if r == .alreadyRunning, snap.phase == .failed { stillOpen = true }
            onChange?()
            return r
        }
        // 不记得上次用的谁（比如换了机器）：现查一遍
        let pre = Preflight.run(paths: paths)
        guard let a = pre.agent() else { launchError = "没找到 Claude Code 或 Codex"; onChange?(); return .failed(launchError) }
        let r = launch(kind: a.kind, bin: a.bin, codex: a.codex)
        onChange?()
        return r
    }

    // MARK: 回答、取消

    func answer(_ qid: String, choice: String, text: String) {
        guard let j = job else { return }
        do { try j.writeAnswer(qid, choice: choice, text: text) } catch {
            launchError = "回答没写进去"
            onChange?()
            return
        }
        pending = (qid, Date())
        hint = .waiting
        relaunchedFor = nil
        tick()
        onChange?()
    }

    /// 取消：放一个 cancel 文件（agent 下一条命令就会停），任务从界面上收起；
    /// 等它确实停了，把整个任务文件夹（连照片）移进废纸篓。
    func cancel() {
        guard let j = job else { return }
        j.requestCancel()
        let dir = j.dir
        dismiss()
        JobCenter.trashWhenQuiet(dir, tries: 60)
    }

    /// 出错后的“删除这个任务”
    func deleteJob() {
        guard let j = job else { return }
        j.requestCancel()
        let dir = j.dir
        dismiss()
        JobCenter.trashWhenQuiet(dir, tries: 60)
    }

    /// 停了 = 进程没了，或者状态已经到头（取消、没做成、做完）。只看进程不够：它停下以后终端窗口常常还开着，照片会一直留在那儿
    private static func trashWhenQuiet(_ dir: URL, tries: Int) {
        let busy: Bool = {
            guard let a = JobFile.readJSON(dir.appendingPathComponent("run/agent.json")), let pid = a["pid"] as? Int, JobFile.pidAlive(pid) else { return false }
            guard let s = JobFile.readJSON(dir.appendingPathComponent("status.json")), ["cancelled", "failed", "done"].contains(s["state"] as? String ?? "") else { return true }
            // 没做成、又点了“继续”，刚重新打开还没动过：状态还是上一次的，它其实正在跑
            return (a["started_at"] as? String ?? "") > (s["updated_at"] as? String ?? "")
        }()
        if busy && tries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { trashWhenQuiet(dir, tries: tries - 1) }
            return
        }
        if busy { return }      // 两分钟还没停（用户把终端晾着）：先留着，不硬删，下次启动再看（见 restore）
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return }
        if ProcessInfo.processInfo.environment["CATPETS_DEBUG"] == "1" {
            // 自测实例不往用户的废纸篓里放东西：挪到旁边的 trashed/
            let bin = dir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("trashed", isDirectory: true)
            try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
            try? fm.moveItem(at: dir, to: bin.appendingPathComponent(dir.lastPathComponent))
        } else {
            try? fm.trashItem(at: dir, resultingItemURL: nil)
        }
    }

    // MARK: 手动贴图

    /// 用户拖回来的一张图，存成问题里说的那个名字。返回出错的话（nil = 放好了）
    func dropImage(_ src: URL, need name: String) -> String? {
        guard let j = job, let q = snap.question, let n = q.needs.first(where: { $0.name == name }) else { return "现在不需要这张图" }
        do {
            try PhotoImport.convertPNG(src, to: j.dir.appendingPathComponent(n.saveAs))
        } catch {
            return "\(error)"
        }
        tick(force: true)
        return nil
    }

    // MARK: 盯着

    func tick(force: Bool = false) {
        guard let j = job else { return }
        defer { keepAwake() }
        var s = j.read()
        if s.phase == .formatTooNew { snap = s; changed(force); return }
        let came = s.runAt != nil && s.runAt != openedFrom       // run/ 里有这一次的记录了
        if let at = openingAt {
            if came { openingAt = nil }
            else if Date().timeIntervalSince(at) > openPatience { openingAt = nil; launchError = JobCenter.notOpened }
        } else if came, launchError == JobCenter.notOpened { launchError = "" }       // 只是开得慢，后来还是打开了
        // 接着做时，它第一次写的状态会把上一次没做成的那句话原样带过来。放在“正在做”下面会让人以为又没做成，所以不显示
        if s.phase == .failed { lastFailure = s.message }
        else if !s.lastFailure.isEmpty { lastFailure = s.lastFailure }
        else if s.phase == .running, !lastFailure.isEmpty, s.message == lastFailure { s.message = "" }
        // 画动作时重画一张，制作工具写的状态不带“做到第几个”：接着用上一次的，不然那一行会没了，进度条也往回跳
        if s.phase == .running, s.stepPhase == "actions", s.subTotal == nil, snap.stepPhase == s.stepPhase { s.subDone = snap.subDone; s.subTotal = snap.subTotal }
        if stillOpen, s.phase != .failed || s.liveness != .alive && agentKind != "prepare" { stillOpen = false }       // 接着做了，或者那个窗口关了

        // 回答送到了没有（约定里的那张表）
        if let q = s.question, pending == nil, j.hasAnswer(q.id), s.lastAnswer != q.id {
            // 应用重启前写的回答：按文件时间接着算
            let at = (try? FileManager.default.attributesOfItem(atPath: j.answerFile(q.id).path))?[.modificationDate] as? Date
            pending = (q.id, at ?? Date())
        }
        if let p = pending {
            if s.lastAnswer == p.qid || s.question?.id != p.qid {
                pending = nil
                hint = .none
            } else if s.listenerAlive {
                hint = .waiting
            } else if s.liveness == .alive || s.liveness == .unknown {
                hint = Date().timeIntervalSince(p.at) < patience && !(s.stop?.sure ?? false) ? .waiting : .sayContinue
            } else if relaunchedFor != p.qid {
                // 没人在听：再走一次第 2 步（每个回答只自动重启一次）
                relaunchedFor = p.qid
                if case .failed = resume() { hint = .none } else { hint = .relaunched }
                s = j.read()
            } else if hint != .relaunched {
                hint = .waiting
            }
        } else {
            hint = .none
        }

        // 它报一次进度不一定换字（同一句会连着报好几次），按看得见的那几样算
        let face = "\(j.id)|\(s.phase)|\(s.stepPhase)|\(s.message)|\(s.subDone ?? -1)|\(s.subTotal ?? -1)"
        if face != sameFace { sameFace = face; sameSince = min(s.updatedAt ?? Date(), Date()) }

        snap = s
        if s.phase == .done && !s.imported && !importTried {
            importTried = true
            importPack()
            snap = j.read()
        }
        changed(force)
    }

    private func changed(_ force: Bool) {
        let s = snap
        let sig = "\(s.phase)|\(s.liveness)|\(s.seq)|\(hint)|\(s.imported)|\(importProblems.count)|\(s.question?.needs.filter { $0.present }.count ?? 0)|\(s.listenerAlive)|\(s.looksStalled)|\(s.toolsReady != nil)|\(s.quietAtStart)|\(launchError)|\(opening)|\(stillOpen)|\(s.say.isEmpty)|\(s.stop.map { $0.why.rawValue + $0.words } ?? "")"
        if !signature.isEmpty, sig != signature { movedAt = Date() }
        // 时间到了也要换一句话（额度恢复了、过了零点），可是那不算它有新动静。图画好了（“正在画”变成“画好了”）时状态没有重写过，也在这里认出来
        let look = sig + s.message + (s.stop?.face ?? "") + s.heldFace + "|\(sameMinutes ?? 0)|\(s.noWalk)"
        if force || look != shown {
            signature = sig
            shown = look
            onChange?()
        }
    }

    // MARK: 制作时不让电脑自动睡着

    /// 要做几个小时，多半是开着过夜：没人动电脑它就自己睡了，任务跟着停。所以真有人在做的时候拦住“因为没人用而睡”
    /// （屏幕照常会关；合上盖子拦不住，界面上写了）。等用户回答、中断、失败、做完时都不拦。
    private var working: Bool {
        guard job != nil else { return false }
        let s = snap
        switch s.phase {
        case .starting: return s.liveness == .alive && !s.quietAtStart
        case .running: return s.liveness == .alive ? !s.quietAtStart && (halted.map { $0.goesOn || !$0.sure } ?? true) : s.liveness == .unknown       // 用户自己开的 agent：不知道还在不在，只看多久没动静
        case .needsAnswer: return s.liveness == .alive && !s.quietAtStart && hint == .waiting       // 答完了，它正要接着做
        default: return false
        }
    }
    /// 进程还在、却这么久没有一点新动静，多半是停在终端里了，不再拦。实测有的一步要算两个多小时，所以要比那长得多
    private var awakeLimit: TimeInterval { env["CATPETS_AWAKE_LIMIT"].flatMap { Double($0) } ?? 4 * 3600 }

    private func keepAwake() {
        // 额度是按五小时算的：用完以后最多要等将近五小时，恢复时电脑得醒着，它才会自己接着做
        let want = working && Date().timeIntervalSince(movedAt) < awakeLimit * (halted?.goesOn == true ? 1.35 : 1)
        guard want != (awake != nil) else { return }
        if let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
        else { awake = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "DunDun is making a pet") }     // 用英文：主人用 pmset -g assertions 查是谁不让睡时，中文在那里是空白
        NSLog("CatPets: 制作时不让电脑自动睡着：%@", want ? "开" : "关")
    }

    /// 第 5 步：自己校验成品包，拷到 pets/ 旁边的临时名字再改名进去，加载成功才写 imported.json
    private func importPack() {
        guard let j = job else { return }
        let fm = FileManager.default
        guard let pack = snap.resultPack else {
            importProblems = [snap.packProblem.isEmpty ? "找不到成品包" : snap.packProblem]
            return
        }
        let bad = PackImport.validate(pack: pack, expectID: j.petID)
        if !bad.isEmpty { importProblems = bad; return }
        let dest = paths.pets.appendingPathComponent(j.petID, isDirectory: true)
        var fresh = false
        if fm.fileExists(atPath: dest.path) {
            // 上次拷进去了、还没来得及记下来应用就退了：是同一只就接着用，不是就不覆盖
            guard let old = Pet.load(dir: dest), old.id == j.petID, PackImport.sameManifest(pack, dest) else {
                importProblems = ["素材文件夹里已经有一只编号相同的宠物，没有覆盖它"]
                PackImport.detail[importProblems[0]] = "pets/\(j.petID)"
                return
            }
        } else {
            do { _ = try PackImport.install(pack: pack, id: j.petID, petsDir: paths.pets); fresh = true } catch {
                importProblems = ["\(error)"]
                return
            }
        }
        guard onInstalled?(j.petID) ?? false else {
            if fresh { try? fm.removeItem(at: dest) }
            importProblems = ["应用加载不了这个成品包"]
            return
        }
        do { try j.markImported() } catch {
            importProblems = ["成品已经上桌面，但任务文件夹写不进去"]
            return
        }
        importedPet = j.petID
        importProblems = []
        let work = j.dir.appendingPathComponent("work")
        DispatchQueue.global(qos: .utility).async { WorkFolder.tidy(work) }       // 中间帧有几百张，别卡着界面删
    }

    /// 校验没过时的“再检查一次”
    func retryImport() {
        importProblems = []
        importTried = false
        tick(force: true)
    }

    // MARK: 自测

    func debugState() -> [String: Any] {
        guard let j = job else { return ["job": NSNull()] }
        let s = snap
        var o: [String: Any] = [
            "job": j.id, "dir": j.dir.path, "pet": j.petID, "phase": "\(s.phase)", "liveness": "\(s.liveness)", "seq": s.seq,
            "message": s.message, "step": [s.stepIndex, s.stepTotal], "stepTitle": s.stepTitle, "images": [s.imagesUsed, s.imagesMax],
            "hint": "\(hint)", "interrupted": s.interrupted, "imported": s.imported, "importProblems": importProblems,
            "importedPet": importedPet ?? NSNull(), "error": s.errorCode, "errorMessage": s.errorMessage, "retryable": s.retryable,
            "missing": s.resultMissing.map { $0.state }, "states": s.resultStates, "launchError": launchError, "active": active, "line": stepLine,
            "lastAnswer": s.lastAnswer ?? NSNull(), "reviewBy": s.reviewBy, "reviewIndependent": s.reviewIndependent, "stalled": s.looksStalled, "toolsReady": s.toolsReady != nil, "quiet": s.quietAtStart, "listener": s.listenerAlive, "answered": answered, "answerReceived": answerReceived, "awake": awake != nil,
            "opening": opening, "stillOpen": stillOpen, "stop": s.stop?.why.rawValue ?? "", "halted": halted?.why.rawValue ?? "", "wait": halted?.wait?.rawValue ?? "", "needsYou": needsYou, "held": s.heldFace,
        ]
        if let q = s.question {
            o["question"] = ["id": q.id, "kind": q.kind, "text": q.text, "options": q.options.map { ["id": $0.id, "label": $0.label, "text": $0.wantsText] },
                             "images": q.images.count, "compare": q.compare.count,
                             "needs": q.needs.map { ["name": $0.name, "present": $0.present, "prompt": $0.prompt != nil, "refs": $0.refs.count] }] as [String: Any]
        }
        return o
    }
}

extension PackImport {
    /// 两个文件夹里的 pet.json 是不是同一份
    static func sameManifest(_ a: URL, _ b: URL) -> Bool {
        guard let x = try? Data(contentsOf: a.appendingPathComponent("pet.json")), let y = try? Data(contentsOf: b.appendingPathComponent("pet.json")) else { return false }
        return x == y
    }
}

extension JobStore {
    /// 换一种画图办法重做（比如改成手动贴图）：request.json 写了不改，所以另开一个任务，照片拷过去
    static func clone(_ old: Job, source: String, paths: JobPaths) throws -> URL {
        try create(draft(of: old), source: source, paths: paths)
    }

    /// 一个任务当初填的表：名字、猫狗、画风、备注、照片（还在它自己的文件夹里）
    static func draft(of old: Job) -> JobDraft {
        var d = JobDraft()
        d.name = old.petName
        d.species = old.pet["species"] as? String ?? "cat"
        d.style = old.request["style"] as? String ?? "realistic"
        d.notes = old.pet["notes"] as? String ?? ""
        for p in (old.request["photos"] as? [[String: Any]]) ?? [] {
            guard let f = JobFile.inside(old.dir, p["file"]), let v = PhotoView(rawValue: p["view"] as? String ?? "") else { continue }
            d.photos.append((f, v))
        }
        return d
    }
}
