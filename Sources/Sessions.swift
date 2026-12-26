import AppKit

enum SessionState: String {
    case quiet      // 会话开着但没在干活：猫自己玩
    case working    // Claude 在干活
    case approval   // 等你批准
    case waiting    // 等你回复
    case done       // 刚做完（跳一下，然后看是在问你、还是只是说完了）
    case finished   // 这轮说完了，没在问你：不催
    case background // 这轮说完了，但它起的后台任务或定时唤醒还在跑：不催
    case failed     // 出错了

    var label: String {
        switch self {
        case .quiet: return "空闲"
        case .working: return "干活中"
        case .approval: return "等你批准"
        case .waiting: return "等你回复"
        case .done: return "做完了"
        case .finished: return "这轮说完了"
        case .background: return "后台在跑"
        case .failed: return "出错了"
        }
    }
    var needsUser: Bool { self == .approval || self == .waiting || self == .done || self == .failed }
    /// 抢猫的优先级：需要你 > 出错 > 已完成 > 运行中 > 空闲
    var rank: Int {
        switch self {
        case .approval, .waiting: return 4
        case .failed: return 3
        case .done: return 2
        case .working, .finished, .background: return 1
        case .quiet: return 0
        }
    }
}

/// 会话从哪个编码助手来。以后接别的助手时在这里加一种，并声明它支持哪些操作；
/// 分配、列表、气泡只看统一的 Session，不关心来源。
struct SessionSource: Equatable {
    let id: String
    let displayName: String
    let canApprove: Bool      // 能在气泡里批准或拒绝
    let canReply: Bool        // 能在气泡里回一句
    let canStop: Bool         // 能从桌宠停止任务

    static let claudeCode = SessionSource(id: "claude-code", displayName: "Claude Code",
                                          canApprove: true, canReply: true, canStop: true)
}

final class Session {
    let id: String
    var source = SessionSource.claudeCode
    var cwd: String = ""
    var state: SessionState = .quiet { didSet { if !isOver { looked = false } } }
    var stateSince = Date()
    var looked = false            // 做完的这一条用户点过了，看完就收走（见 SessionManager.seen）
    var lastEvent = Date()
    let created = Date()
    var termBundle: String = ""
    var pid: Int32 = 0
    var nonInteractive = false   // claude -p 这类没人守着的会话（钩子脚本报上来的）
    var petID: String?
    var muted = false             // 用户在列表里选了“不显示这个会话”：只对这个会话，等批准和出错时照样出现
    var background: Bool?         // 项目讨论串开的后台会话（见 SessionHead）；nil = 还没看出来
    var backgroundReads = 0       // 看过几次记录文件
    var backgroundReading = false
    var holdUntil = Date.distantPast   // 可能是后台会话、还没看出来：先不显示，免得气泡冒一下又没了
    var stopping = false          // 用户点了停止，等下一次用工具前生效
    var lastMessage = ""          // 这一轮 Claude 最后那段话（Stop 时带来的）。只放内存
    var home = ""                 // 会话开在哪个文件夹（cwd 会跟着 cd 变，这个不变）
    var making: Project?          // 应用自己让它在这里做宠物的会话：气泡里已经有“正在做：…”那一行，不再单独占一行
    var claudeProject: Project?   // 讨论串会话：哪个 Claude 项目
    var thread = ""               // 讨论串会话：哪个讨论串
    var folder: Project?          // 开的那个文件夹就认得出是哪个项目
    var follow = ProjectFollow()  // 开在总文件夹、临时目录里的：看它实际动哪里的文件
    let book = NameBook()         // 只在 NameReader 的队列上用
    var names = SessionNames()    // 会话名的几个来源
    var nameAt = Date.distantPast
    var nameQueued = false
    /// 第一行写哪个项目。讨论串会话的项目名还没读到时先空着，免得先写文件夹再改口
    var project: Project? {
        if let m = making { return m }
        if let c = claudeProject { return c }
        if headPending { return nil }
        return folder ?? follow.current
    }
    /// 点了它去哪里
    var place: Place {
        // 桌面应用登记过、后来又在终端里接着跑的，去终端
        let id = names.host.isEmpty && (termBundle.isEmpty || termBundle == Place.claude) ? names.desk : names.host
        let k = background == true ? claudeProject?.key ?? "" : ""
        return Place(bundle: termBundle, session: id, project: k.hasPrefix("claude:") ? String(k.dropFirst(7)) : "", thread: thread)
    }
    var headPending: Bool { backgroundReads < 8 && (background == true || (background == nil && holdUntil > Date())) }
    /// 会话名；没有像样的是空的
    var sessionName: String {
        if making != nil { return "" }
        var n = names
        if !customTitle.isEmpty { n.custom = customTitle }
        return SessionName.pick(n, folder: home, project: project?.name ?? "")
    }
    var customTitle = ""          // 用户自己给会话起的名字（SessionStart 带来的 session_title）
    var promptTitle = ""          // 用户最近一句像任务的话（清理过）。只放内存
    var handoffTitle = ""         // 别的会话写来的交接说明里概括任务的那一句。只放内存
    var handoffLive = false       // 上面那份交代还在做（这一轮没说完）：随它一起转来的用户的话不顶掉它
    var question: Question?       // Claude 用提问工具在问的（还没答）
    var pendingTool = ""          // 等批准的是哪个工具（气泡里点不了、要去终端确认时用来写清是什么）
    var pendingInput: Any?
    var interrupted = false       // 这一轮是被用户打断的
    var recovered = false         // 已经试过从会话记录里找回标题（一个会话只试一次）
    var turnStart = Date()        // 这一轮从什么时候开始
    var turnID = ""               // 事件里的 prompt_id，认同一轮
    var speech = Words.Speech()   // Claude 这一轮说的话（MessageDisplay）
    /// 现在显示着的：做到哪、Claude 最近一句、这一步、正在改的文件。四样一起换，换一次至少停 2 秒
    struct Shown: Equatable { var doing = "思考中", said = "", step = "思考中", file = "" }
    var shown = Shown()
    var doingAt = Date.distantPast
    var doingFlush = false

    struct Question { var text: String; var options: [String]; var more: Int }

    /// 做到哪，按顺序：Claude 最近说的一句 > 正在动的文件 > 子代理的说明、搜索词 > 命令在做什么（自带中文说明就用说明） > 思考中
    var nowDoing: String { speech.last.map { Words.show(Words.forUser($0)) }.flatMap { $0.isEmpty ? nil : $0 } ?? stepText }
    /// 不靠 Claude 的话时写什么
    var stepText: String { step.isEmpty ? "思考中" : step }
    var step = ""
    var stepFile = ""

    /// chinese：任务是中文的，或者还没有标题。这时英文的说明不照抄，按命令本身写成中文
    static func describeStep(tool: String, input: [String: Any], chinese: Bool = true) -> (text: String, file: String) {
        func str(_ k: String) -> String { ((input[k] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let path = str("file_path").isEmpty ? str("notebook_path") : str("file_path")
        let file = path.isEmpty ? "" : Words.show((path as NSString).lastPathComponent, max: 80)
        func with(_ head: String, _ v: String) -> String { v.isEmpty ? "" : head + Words.show(v) }
        let about = str("description"), foreign = chinese && !Brief.isChinese(about)
        switch tool {
        case "Edit", "MultiEdit", "NotebookEdit": return (with("在改 ", file), file)
        case "Write": return (with("在写 ", file), file)
        case "Read": return (with("在看 ", file), "")
        case "Agent", "Task": return (foreign ? "子代理在干活" : with("", about), "")
        case "Glob":
            // 通配符不给人看：**/*about* → about，*.swift → .swift 文件
            let n = (str("pattern") as NSString).lastPathComponent.filter { !"*?{}[]!".contains($0) }
            return (n.isEmpty ? "在找文件" : n.hasPrefix(".") ? with("在找 ", n) + " 文件" : with("在找 ", n), "")
        case "Grep":
            // 正则只取第一个候选，去掉记号；剩不下字就不写要搜什么
            let n = (str("pattern").components(separatedBy: "|").first ?? "")
                .replacingOccurrences(of: "\\\\[a-zA-Z][*+?]?", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "[\\\\^$()\\[\\]*+?{}]", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            return (n.isEmpty ? "在搜代码" : with("在搜 ", n), "")
        case "WebSearch": return (with("在搜 ", str("query")), "")
        case "WebFetch": return (with("在看 ", URL(string: str("url"))?.host ?? ""), "")
        case "Bash": return (foreign ? CommandWords.say(str("command")) : with("", about), "")
        case "PowerShell": return (foreign ? "在跑命令" : with("", about), "")
        default: return ("", "")
        }
    }
    var asking = false            // Claude 最后那段话是在问你（或者用了 AskUserQuestion）
    /// 做完了（或者被停下了），也没在问你
    var isOver: Bool { (state == .done || state == .finished) && !asking }
    var backgroundCount = 0       // Stop 时还在跑的后台任务数
    var cronCount = 0             // Stop 时还挂着的定时唤醒数
    /// 任务：用户最近一句像任务的话 > 交接说明里的那一句；拿不准的不写，都没有是空的。
    /// 来了新的交接说明，以前的都不算了。出口再查一遍：带绝对路径的一律当作没有
    var taskTitle: String { making != nil ? "" : TaskTitle.safe(promptTitle) ?? TaskTitle.safe(handoffTitle) ?? "" }
    var errorKind = ""            // StopFailure 的错误类型
    var halt: JobStop?            // 停在哪一种上；额度用完、它写了什么时候恢复的，知道是几点
    var errorText: String {
        switch errorKind {
        case "rate_limit": return "额度或频率受限"
        case "authentication_failed", "oauth_org_not_allowed": return "登录失效"
        case "account_on_hold", "billing_error": return "账号或账单问题"
        case "invalid_request": return "请求无效"
        case "model_not_found": return "模型不可用"
        case "server_error": return "网络或服务异常"
        case "max_output_tokens": return "输出太长被截断"
        case "cloud_credential_error": return "云端凭据问题"
        default: return "接口报错"
        }
    }
    init(id: String) { self.id = id }
    var label: String { stopping ? "正在停止…" : state.label }
}

/// 管会话和猫的对应关系：新会话派给手上会话最少的猫（并列时随机），派了就不换；
/// 一只猫可以管多个会话，它的动作和气泡跟着其中最要紧的那个。
final class SessionManager {
    private(set) var sessions: [String: Session] = [:]
    var availablePets: () -> [String] = { [] }          // 现在在桌面上的猫
    var onChange: ((String) -> Void)?                   // 某只猫的会话或状态变了
    var onAnyChange: (() -> Void)?                      // 任何会话变了（桌面上一只猫都没有时，菜单栏图标靠它更新）
    var lastEventAt: Date?
    static var doneLinger: TimeInterval = 4

    var showBackground: () -> Bool = { true }           // 菜单里“显示讨论串的后台会话”
    var making: (String) -> Project? = { _ in nil }     // 开在这个文件夹里的会话是不是在替用户做宠物
    var hasPermission: (String) -> Bool = { _ in false }
    var hasDraft: (Session) -> Bool = { _ in false }    // 它的回复框里有没发出去的字
    var isHeld: (Session) -> Bool = { _ in false }      // 鼠标正停在它那个气泡上，或者正在里面打字

    /// 用户关了“显示讨论串的后台会话”时，它们只在要用户本人管的时候出来：等批准、提问工具在问、登录或额度出了问题
    func isShown(_ s: Session) -> Bool {
        // 在做宠物的那个会话：进度、停没停下都由“正在做：…”那一行说，它只在真的等人点的时候出来
        if s.making != nil { return s.state == .approval || hasPermission(s.id) || s.state == .waiting && s.question != nil }
        if s.background == false || showBackground() { return true }
        if s.background == nil, s.holdUntil < Date() { return true }
        if s.state == .approval || hasPermission(s.id) { return true }
        if s.state == .waiting, s.question != nil { return true }
        return s.state == .failed && ["rate_limit", "authentication_failed", "oauth_org_not_allowed", "account_on_hold", "billing_error", "cloud_credential_error"].contains(s.errorKind)
    }
    var hiddenBackground: Int { sessions.values.filter { $0.background == true && $0.state != .quiet && !isShown($0) }.count }

    /// 看一眼会话记录的开头：是不是后台会话、哪个 Claude 项目、开在哪个文件夹。看全了就不再看；刚开始时记录还没写到，过一会儿再看，最多 8 次
    private func markBackground(_ s: Session, _ event: [String: Any]) {
        guard s.background == nil || (s.background == true && s.claudeProject == nil), !s.backgroundReading, s.backgroundReads < 8,
              let path = event["transcript_path"] as? String, !path.isEmpty else { return }
        if s.backgroundReads == 0, SessionHead.maybe((event["prompt"] as? String) ?? "") {
            s.holdUntil = Date().addingTimeInterval(10)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10.1) { [weak self, weak s] in if let s = s { self?.refresh(s) } }
        }
        look(s, path)
    }
    private func look(_ s: Session, _ path: String) {
        s.backgroundReading = true
        s.backgroundReads += 1
        DispatchQueue.global(qos: .utility).async { [weak self, weak s] in
            let r = SessionHead.read(path)
            DispatchQueue.main.async {
                guard let self = self, let s = s, self.sessions[s.id] === s else { return }
                s.backgroundReading = false
                if !r.cwd.isEmpty, r.cwd != s.home { self.settle(s, r.cwd) }
                let known = s.background
                if let b = r.background { s.background = b }
                if let p = r.project { s.claudeProject = p; s.thread = r.thread }
                if s.background != known || r.project != nil || s.backgroundReads >= 8 { self.refresh(s) }
                // 还在等着决定显不显示、或者还没读到项目名的：不等下一个事件，自己过一会儿再看
                guard s.background == true ? s.claudeProject == nil : (s.background == nil && s.holdUntil > Date()), s.backgroundReads < 8 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self, weak s] in
                    guard let self = self, let s = s, self.sessions[s.id] === s, s.claudeProject == nil, s.background != false, !s.backgroundReading, s.backgroundReads < 8 else { return }
                    self.look(s, path)
                }
            }
        }
    }

    // MARK: 哪个项目、叫什么（规则在 ProjectName、SessionName，都在后台线程读）

    /// 会话开在哪个文件夹定下来了（第一个事件里的，或者记录开头写的）
    private func settle(_ s: Session, _ dir: String) {
        s.home = dir
        s.making = making(dir)
        ProjectFinder.place(dir) { [weak self, weak s] p in
            guard let self = self, let s = s, self.sessions[s.id] === s, s.home == dir, s.folder != p else { return }
            s.folder = p
            self.refresh(s)
        }
    }
    private func follow(_ s: Session, _ calls: [(tool: String, input: [String: Any], cwd: String)], older: Bool = false) {
        if calls.isEmpty || s.folder != nil || s.claudeProject != nil { return }
        ProjectFinder.owners(calls, base: s.home) { [weak self, weak s] found in
            guard let self = self, let s = s, self.sessions[s.id] === s, s.folder == nil else { return }
            if older, !s.follow.isEmpty { return }
            var changed = false
            for p in found where s.follow.add(p) { changed = true }
            if changed { self.refresh(s) }
        }
    }
    /// 有新动静时看看名字变了没有：每个会话最多两秒看一次，文件没变过就不读
    private func readName(_ s: Session, _ event: [String: Any]) {
        guard !s.nameQueued else { return }
        s.nameQueued = true
        let sid = s.id, pid = s.pid, home = s.home, path = (event["transcript_path"] as? String) ?? "", book = s.book
        NameReader.queue.asyncAfter(deadline: .now() + max(0, 2 - Date().timeIntervalSince(s.nameAt))) { [weak self, weak s] in
            let n = book.look(sid: sid, pid: pid, folder: home, transcript: path)
            DispatchQueue.main.async {
                guard let self = self, let s = s else { return }
                s.nameQueued = false
                s.nameAt = Date()
                guard self.sessions[s.id] === s, n != s.names else { return }
                // 记录里的名字变了 = 刚改过名，比钩子上次带来的新
                if n.custom != s.names.custom, !n.custom.isEmpty, !s.names.custom.isEmpty || s.customTitle.isEmpty { s.customTitle = n.custom }
                s.names = n
                self.refresh(s)
            }
        }
    }
    private func refresh(_ s: Session) {
        guard sessions[s.id] === s else { return }
        if let p = s.petID { onChange?(p) }
        onAnyChange?()
    }

    /// 这只猫手上的会话，最要紧的在前（需要你 > 出错 > 已完成 > 运行中 > 空闲，同档最近有动静的在前）
    func sessions(forPet id: String) -> [Session] {
        sessions.values.filter { $0.petID == id && isShown($0) }.sorted { a, b in
            if a.state.rank != b.state.rank { return a.state.rank > b.state.rank }
            if a.lastEvent != b.lastEvent { return a.lastEvent > b.lastEvent }
            return a.id < b.id
        }
    }

    func session(forPet id: String) -> Session? { sessions(forPet: id).first }

    func handle(event: [String: Any], headers: [String: String], claudePid: Int32) {
        guard let sid = event["session_id"] as? String, !sid.isEmpty,
              let name = event["hook_event_name"] as? String else { return }
        lastEventAt = Date()
        if name == "MessageDisplay" { heard(sid, event, headers, claudePid); return }
        // 子代理里的事件不代表主会话的状态
        if let agent = event["agent_id"] as? String, !agent.isEmpty,
           name != "PreToolUse", name != "PostToolUse" { return }

        if name == "SessionEnd" {
            remove(sid)
            return
        }
        defer { onAnyChange?() }
        let fresh = sessions[sid] == nil
        let s = session(sid, event, headers, claudePid)
        let inAgent = !((event["agent_id"] as? String) ?? "").isEmpty
        if headers["x-noninteractive"] == "1" { s.nonInteractive = true }
        // 会话的名字：SessionStart 和每次 UserPromptSubmit 都带（起了名字才有），中途改名跟着更新
        if name == "SessionStart" || name == "UserPromptSubmit", let t = event["session_title"] as? String {
            let c = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !c.isEmpty { s.customTitle = String(c.prefix(TaskTitle.maxChars)) }
        }
        if name == "Stop" {
            s.looked = false
            if let m = event["last_assistant_message"] as? String { s.lastMessage = m }
            s.asking = TaskTitle.isAsking(s.lastMessage)
            s.interrupted = false
            s.handoffLive = false
            // 这轮说完时它自己起的后台任务、定时唤醒还有几个在跑（Claude Code 在 Stop 事件里直接给）
            s.backgroundCount = ((event["background_tasks"] as? [[String: Any]]) ?? []).filter { ($0["status"] as? String ?? "running") == "running" }.count
            s.cronCount = ((event["session_crons"] as? [Any]) ?? []).count
        }
        if name == "UserPromptSubmit" {
            s.asking = false
            s.interrupted = false
            s.lastMessage = ""
            s.backgroundCount = 0
            s.cronCount = 0
            let p = (event["prompt"] as? String) ?? "", mine = Words.task(prompt: p)
            if Words.isHandoff(p) {
                // 新的交代：有能用的话就换成它；只是接着说手上那件事，或者取不出、又没说换了事：原来的还算数
                let t = Words.handoff(prompt: p)
                if t != nil ? !Words.isSameJob(p) : Words.isOtherJob(p) {
                    s.handoffTitle = t ?? ""
                    s.promptTitle = ""
                }
                s.handoffLive = !s.handoffTitle.isEmpty
            } else if let t = mine, !(s.handoffLive && Words.isForwarded(p)) { s.promptTitle = t }
            // 一轮还在跑时插进来的后台通知、子代理交回不算新的一轮；别的会话写来的交代和用户插话一样算，之前说的话不留
            if !(s.state == .working && !Words.isHandoff(p) && mine == nil && TaskTitle.lines(prompt: p, firstOnly: true).isEmpty) {
                s.turnID = (event["prompt_id"] as? String) ?? ""
                s.turnStart = TaskTitle.clock
                s.speech.reset()
                s.step = ""
                s.stepFile = ""
                s.doingAt = .distantPast
            }
        }
        // Claude 用提问工具在问你：就是在等你回复
        // 提问会同时来一个 PermissionRequest（谁先到都行）：先按提问算，不当成等批准
        let tool = (event["tool_name"] as? String) ?? ""
        let asks = tool == "AskUserQuestion" && !s.nonInteractive
        let askingNow = asks && (name == "PreToolUse" || name == "PermissionRequest")
        if askingNow {
            s.asking = true
            let qs = ((event["tool_input"] as? [String: Any])?["questions"] as? [[String: Any]]) ?? []
            let opts = ((qs.first?["options"] as? [[String: Any]]) ?? []).compactMap { $0["label"] as? String }
            s.question = Session.Question(text: (qs.first?["question"] as? String) ?? "", options: opts, more: max(qs.count - 1, 0))
        } else if ["UserPromptSubmit", "Stop", "StopFailure", "Interrupt", "SessionStart"].contains(name) || (asks && name.hasPrefix("PostToolUse")) {
            s.question = nil
        }
        // 没等到答案的回执（比如在终端里按掉了），它已经接着干别的了：不再写“在问你”
        if name == "PreToolUse", !inAgent, !asks, s.question != nil, Date().timeIntervalSince(s.stateSince) > 2 { s.question = nil }
        if name == "PermissionRequest", !askingNow {
            s.pendingTool = tool
            s.pendingInput = event["tool_input"]
        } else if name == "Elicitation" {
            s.pendingTool = ""
            s.pendingInput = nil
        }
        if name == "PreToolUse" { follow(s, [(tool, (event["tool_input"] as? [String: Any]) ?? [:], s.cwd)]) }
        if name == "PreToolUse", !inAgent, !asks {
            // 子代理里的每一步不写：写它自己的说明
            (s.step, s.stepFile) = Session.describeStep(tool: tool, input: (event["tool_input"] as? [String: Any]) ?? [:],
                                                         chinese: s.taskTitle.isEmpty || Brief.isChinese(s.taskTitle))
        }
        if name == "Interrupt" { s.interrupted = true }
        if name == "StopFailure" {
            s.errorKind = (event["error"] as? String) ?? ""
            s.halt = JobStop.parse(event, at: Date())
        }
        if ["UserPromptSubmit", "Stop", "StopFailure", "Interrupt"].contains(name) { s.stopping = false }

        var new: SessionState? = nil
        switch name {
        case "SessionStart": new = .quiet
        case _ where askingNow: new = .waiting
        // 问题还没答，同一时刻别的工具、提醒的动静不把“在问你”顶掉
        case "PreToolUse", "PostToolUse", "PostToolUseFailure", "Notification": if s.question != nil { break }; new = nextState(name, event, s)
        case "UserPromptSubmit": new = .working
        // 非交互会话（claude -p）没有人去批准，Claude Code 自己马上处理：不进“等你批准”，照常算在干活
        case "PermissionRequest", "Elicitation": new = s.nonInteractive ? .working : .approval
        // 说完了但后台还有东西在跑：不跳、不催，直接标“后台在跑”
        case "Stop" where Words.isGreeting(s.lastMessage) && s.backgroundCount + s.cronCount == 0: new = .quiet     // 只打了个招呼：没干活
        case "Stop": new = (s.backgroundCount + s.cronCount > 0 && !s.asking) ? .background : .done
        case "StopFailure": new = .failed
        case "Interrupt": new = .finished
        default: break
        }
        if let n = new, n != s.state {
            s.state = n
            s.stateSince = Date()
        }
        if fresh, name != "UserPromptSubmit" { s.turnStart = TaskTitle.clock }
        if fresh { recover(s, event) }
        markBackground(s, event)
        readName(s, event)
        publish(s, notify: false)
        assign()
        if let p = s.petID { onChange?(p) }
        if s.state == .done {
            // “做完了”停留一会儿，然后：它在问你 → “等你回复”；否则 → “这轮说完了”
            let since = s.stateSince
            DispatchQueue.main.asyncAfter(deadline: .now() + SessionManager.doneLinger) { [weak self, weak s] in
                guard let self = self, let s = s, self.sessions[s.id] === s,
                      s.state == .done, s.stateSince == since else { return }
                s.state = s.asking ? .waiting : .finished
                s.stateSince = Date()
                self.assign()
                if let p = s.petID { self.onChange?(p) }
                self.onAnyChange?()
            }
        }
    }

    private func nextState(_ name: String, _ event: [String: Any], _ s: Session) -> SessionState? {
        if name != "Notification" { return .working }
        let t = (event["notification_type"] as? String) ?? ""
        if t == "permission_prompt" || t == "elicitation_dialog" || t == "agent_needs_input" { return s.nonInteractive ? nil : .approval }
        // idle_prompt 是“说完一分钟没人理”的例行提醒，每一轮都会来：不当成在等你回复，状态不变
        return nil
    }

    private func session(_ sid: String, _ event: [String: Any], _ headers: [String: String], _ claudePid: Int32) -> Session {
        let s: Session
        if let e = sessions[sid] { s = e } else {
            s = Session(id: sid)
            sessions[sid] = s
        }
        s.lastEvent = Date()
        if let cwd = event["cwd"] as? String, !cwd.isEmpty {
            s.cwd = cwd
            if s.home.isEmpty { settle(s, cwd) }
        }
        if let b = headers["x-term-bundle"], !b.isEmpty { s.termBundle = b }
        if claudePid > 1 { s.pid = claudePid }
        return s
    }

    /// Claude 说的话来了一段（一轮能来几十段）：只拼句子；最近一句真变了、又到了能换的时候才去动气泡
    private func heard(_ sid: String, _ event: [String: Any], _ headers: [String: String], _ claudePid: Int32) {
        if let agent = event["agent_id"] as? String, !agent.isEmpty { return }
        let fresh = sessions[sid] == nil
        let s = session(sid, event, headers, claudePid)
        if fresh {
            // 应用中途才起来，第一个事件就是它在说话：它在干活
            s.state = .working
            s.turnStart = TaskTitle.clock
            recover(s, event)
        }
        markBackground(s, event)
        let turn = (event["prompt_id"] as? String) ?? ""
        if !turn.isEmpty, !s.turnID.isEmpty, turn != s.turnID, s.state != .working { return }     // 上一轮的尾巴晚到
        let changed = s.speech.add(id: (event["message_id"] as? String) ?? "", index: (event["index"] as? NSNumber)?.intValue,
                                   delta: (event["delta"] as? String) ?? "", final: (event["final"] as? Bool) ?? false)
        if fresh { assign(); if let p = s.petID { onChange?(p) }; onAnyChange?() }
        if changed { publish(s, notify: true) }
    }

    static var doingHold: TimeInterval = 2
    static var doingChanges = 0         // 自测用

    /// 换“做到哪”那句话：每句至少停 2 秒，两秒内来的只留最后一句。只在真要换时排一次，不留常驻定时器
    private func publish(_ s: Session, notify: Bool) {
        let want = Session.Shown(doing: s.nowDoing, said: s.speech.last.map { Words.show($0) } ?? s.shown.said, step: s.stepText, file: s.stepFile)
        if want == s.shown { return }
        let left = SessionManager.doingHold - Date().timeIntervalSince(s.doingAt)
        if left <= 0 {
            s.shown = want
            s.doingAt = Date()
            SessionManager.doingChanges += 1
            if notify, s.state == .working, let p = s.petID { onChange?(p) }
        } else if !s.doingFlush {
            s.doingFlush = true
            DispatchQueue.main.asyncAfter(deadline: .now() + left + 0.01) { [weak self, weak s] in
                guard let self = self, let s = s, self.sessions[s.id] === s else { return }
                s.doingFlush = false
                self.publish(s, notify: true)
            }
        }
    }

    /// 应用中途重启（或刚装上）后第一次见到一个已经开着的会话、又没有像任务的标题：在后台线程读一次它的记录文件结尾
    private func recover(_ s: Session, _ event: [String: Any]) {
        guard !s.recovered, s.promptTitle.isEmpty, let path = event["transcript_path"] as? String, !path.isEmpty else { return }
        s.recovered = true
        let own = (event["hook_event_name"] as? String) == "UserPromptSubmit"
        let fresh = own && Words.isHandoff((event["prompt"] as? String) ?? "") && Words.isOtherJob((event["prompt"] as? String) ?? "")      // 刚来的是另一件事：以前的任务不算了
        DispatchQueue.global(qos: .utility).async { [weak self, weak s] in
            let found = TranscriptTail.read(path)
            DispatchQueue.main.async {
                guard let self = self, let s = s, self.sessions[s.id] === s, let f = found else { return }
                // 读的时候又来了新的话：以事件里的为准
                if s.promptTitle.isEmpty, s.handoffTitle.isEmpty, !fresh {
                    s.promptTitle = f.task ?? ""
                    s.handoffTitle = f.handoff ?? ""
                }
                self.follow(s, f.calls, older: true)
                if !own, s.turnID.isEmpty, s.state == .working || s.state == .approval || s.state == .waiting {
                    if let t = f.turnStart, t < s.turnStart { s.turnStart = t }
                }
                if !own, s.speech.last == nil, s.shown.said.isEmpty, let t = f.said {
                    if s.state == .working, s.turnID.isEmpty { s.speech.seed(t) } else { s.shown.said = Words.show(t) }
                    self.publish(s, notify: false)
                }
                if let p = s.petID { self.onChange?(p) }
                self.onAnyChange?()
            }
        }
    }

    /// 应用自己知道状态变了（气泡里回复了、停止生效了），不等钩子事件
    func force(_ sid: String, state: SessionState, stopping: Bool? = nil) {
        guard let s = sessions[sid] else { return }
        if let st = stopping { s.stopping = st }
        if s.state != state {
            s.state = state
            s.stateSince = Date()
        }
        s.lastEvent = Date()
        assign()
        if let p = s.petID { onChange?(p) }
        onAnyChange?()
    }

    private func remove(_ sid: String) {
        guard let s = sessions.removeValue(forKey: sid) else { return }
        let pet = s.petID
        assign()
        if let p = pet { onChange?(p) }
        onAnyChange?()
    }

    /// 用户点过这一条、看到了：做完的收走，在问你的、出错的照旧。会话还在，又有新动静照常出来。
    /// 先等半秒：双击的第二下还落在它自己身上，不会点到补上来的那一行，或者气泡底下别的窗口
    static let clickGrace: TimeInterval = 0.5
    func seen(_ sid: String, after wait: TimeInterval = SessionManager.clickGrace) {
        guard let s = sessions[sid], s.isOver else { return }
        s.looked = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self, weak s] in
            guard let self = self, let s = s, self.sessions[s.id] === s, s.looked, !self.hasPermission(s.id), !self.hasDraft(s) else { return }
            self.rest(s)
        }
    }
    /// 回到空闲：不再占一行
    private func rest(_ s: Session) {
        s.state = .quiet
        s.stateSince = Date()
        assign()
        refresh(s)
    }

    /// 猫被隐藏或显示、会话变化后重新分配
    func assign() {
        let pets = availablePets()
        var touched = Set<String>()
        // 猫不在桌面上了：它的会话交给别的猫
        for s in sessions.values {
            if let p = s.petID, !pets.contains(p) { s.petID = nil }
        }
        guard !pets.isEmpty else { return }
        for s in sessions.values.filter({ $0.petID == nil }).sorted(by: { $0.created < $1.created }) {
            var load: [String: Int] = [:]
            for p in pets { load[p] = 0 }
            for o in sessions.values where isShown(o) { if let p = o.petID { load[p, default: 0] += 1 } }
            let least = load.values.min() ?? 0
            if let p = pets.filter({ load[$0] == least }).randomElement() {
                s.petID = p
                touched.insert(p)
            }
        }
        for p in touched { onChange?(p) }
    }

    /// 没人点的，做完的留这么久；在问你的、出错的留久一点，免得漏掉
    static let keepOver: TimeInterval = 10 * 60, keepAsking: TimeInterval = 30 * 60
    /// 锁了屏、屏幕睡了：没人看，不计时；回来以后重新算，离开时做完的才看得到
    var away = false { didSet { if oldValue, !away { cameBack = Date() } } }
    private var cameBack = Date.distantPast

    /// 定时清理：进程没了的会话放掉；说完很久没动静的回到空闲
    func housekeeping(now: Date = Date()) {
        for s in Array(sessions.values) {
            if s.pid > 1, kill(s.pid, 0) != 0, errno == ESRCH {
                remove(s.id)
                continue
            }
            if now.timeIntervalSince(s.lastEvent) > 12 * 3600 {
                remove(s.id)
                continue
            }
            if !away, s.state == .waiting || s.state == .done || s.state == .failed || s.state == .finished,
               now.timeIntervalSince(max(s.stateSince, cameBack)) > (s.isOver ? SessionManager.keepOver : SessionManager.keepAsking), !isHeld(s) { rest(s) }
        }
    }

    func statusJSON(extra: [String: Any] = [:]) -> Data {
        let arr: [[String: Any]] = sessions.values.map {
            ["session_id": $0.id, "cwd": $0.cwd, "state": $0.state.rawValue,
             "source": $0.source.id, "pet": $0.petID ?? "", "pid": Int($0.pid), "term": $0.termBundle, "stopping": $0.stopping,
             "nonInteractive": $0.nonInteractive, "project": $0.project?.name ?? "", "name": $0.sessionName, "background": $0.background.map { $0 as Any } ?? NSNull(), "shown": isShown($0)]
        }
        var obj: [String: Any] = ["sessions": arr]
        for (k, v) in extra { obj[k] = v }
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }
}
