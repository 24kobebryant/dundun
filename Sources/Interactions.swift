import Foundation

/// 气泡里的批准、停止。（回复不经这里：气泡只把字放进剪贴板并切到终端，见 AppDelegate.replyViaTerminal。
/// 旧配置里 Stop 事件上挂着的 /stopwait 请求立即空着放行，钩子随即退出。）
/// 约定：批准只可能来自 decide(...)，而 decide 只由气泡按钮的点击调用
/// （自测时另有只认 test- 开头假会话的调试入口，见 AppDelegate.debug）。
/// 其他任何情况（超时、会话有了新动静、连接断开、功能关闭）都回答空内容，
/// 钩子脚本收到空内容就什么都不输出，Claude Code 照常在终端里问。
final class PendingPermission {
    let id: Int
    let sid: String
    let toolName: String
    let toolInput: Any?
    let detail: String
    let note: String          // 命令自带的说明，原文
    let conn: HookConnection
    init(id: Int, sid: String, toolName: String, toolInput: Any?, detail: String, conn: HookConnection) {
        self.id = id
        self.sid = sid
        self.toolName = toolName
        self.toolInput = toolInput
        self.detail = detail
        self.note = Interactions.note(tool: toolName, input: toolInput)
        self.conn = conn
    }
}

final class Interactions {
    static let permissionWait: TimeInterval = 600     // 气泡最多等这么久，之后只剩终端里的确认框
    /// 这两个工具批准时必须带改写后的输入，气泡不处理，留给终端
    static let terminalOnlyTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    var enabled: () -> Bool = { true }
    var onChange: (() -> Void)?
    /// 停止标记被主会话用掉了
    var onStopped: ((String) -> Void)?
    /// 气泡里点了批准或拒绝（true = 会话继续干活，false = 被要求停下）
    var onDecided: ((String, Bool) -> Void)?

    private(set) var permissions: [PendingPermission] = []
    private(set) var stopFlags = Set<String>()
    private var nextID = 1

    func firstPermission(for sid: String) -> PendingPermission? { permissions.first { $0.sid == sid } }
    func permissionCount(for sid: String) -> Int { permissions.filter { $0.sid == sid }.count }

    // MARK: 钩子来的请求

    func handle(path: String, event: [String: Any], conn: HookConnection) {
        guard let sid = event["session_id"] as? String, !sid.isEmpty,
              let name = event["hook_event_name"] as? String else { conn.respond(); return }
        let isSub = !((event["agent_id"] as? String) ?? "").isEmpty

        // 会话有了新动静：收起已经过时的气泡，让等着的钩子安静退出
        switch name {
        case "UserPromptSubmit", "Stop", "StopFailure", "Interrupt", "SessionEnd":
            if !isSub {
                cancelPermissions { $0.sid == sid }
                stopFlags.remove(sid)
            }
        case "PostToolUse", "PostToolUseFailure":
            // 这个工具已经跑了（用户在终端里答了）：收起对应的那一条
            let tool = (event["tool_name"] as? String) ?? ""
            let input = event["tool_input"]
            if let p = permissions.first(where: { $0.sid == sid && $0.toolName == tool && Interactions.same($0.toolInput, input) }) {
                cancelPermissions { $0 === p }
            }
        default: break
        }
        if path.hasPrefix("/permission"), name == "PermissionRequest" {
            let tool = (event["tool_name"] as? String) ?? ""
            guard enabled(), !tool.isEmpty, !Interactions.terminalOnlyTools.contains(tool) else { conn.respond(); return }
            let p = PendingPermission(id: nextID, sid: sid, toolName: tool, toolInput: event["tool_input"],
                                      detail: Interactions.describe(tool: tool, input: event["tool_input"]), conn: conn)
            nextID += 1
            permissions.append(p)
            conn.onClose = { [weak self, weak p] in
                guard let self = self, let p = p else { return }
                self.permissions.removeAll { $0 === p }
                self.onChange?()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Interactions.permissionWait) { [weak self, weak p] in
                guard let self = self, let p = p else { return }
                self.cancelPermissions { $0 === p }
                self.onChange?()
            }
        } else if path.hasPrefix("/pretool"), name == "PreToolUse" {
            if stopFlags.contains(sid) {
                conn.respond(Data(Interactions.stopJSON.utf8))
                if !isSub {
                    stopFlags.remove(sid)
                    onStopped?(sid)
                }
            } else {
                conn.respond()
            }
        } else {
            conn.respond()
        }
        onChange?()
    }

    private func cancelPermissions(where match: (PendingPermission) -> Bool) {
        let gone = permissions.filter(match)
        permissions.removeAll(where: match)
        for p in gone { p.conn.respond() }
    }

    /// 功能被关掉：全部回到终端
    func cancelAll() {
        cancelPermissions { _ in true }
        onChange?()
    }

    // MARK: 用户在气泡里的操作

    static let allowJSON = #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
    static let denyJSON = #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"用户在桌宠气泡里拒绝了这次操作。","interrupt":false}}}"#
    static let denyStopJSON = #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"用户在桌宠气泡里拒绝了这次操作，并要求停止。","interrupt":true}}}"#
    static let stopJSON = #"{"continue":false,"stopReason":"用户在桌宠里点了停止","hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"用户在桌宠里点了停止"}}"#

    @discardableResult
    func decide(id: Int, _ d: BubbleDecision) -> Bool {
        guard let p = permissions.first(where: { $0.id == id }) else { return false }
        permissions.removeAll { $0 === p }
        switch d {
        case .allow: p.conn.respond(Data(Interactions.allowJSON.utf8))
        case .deny: p.conn.respond(Data(Interactions.denyJSON.utf8))
        case .denyStop:
            p.conn.respond(Data(Interactions.denyStopJSON.utf8))
            cancelPermissions { $0.sid == p.sid }
        }
        onDecided?(p.sid, d != .denyStop)
        onChange?()
        return true
    }

    func requestStop(sid: String) {
        stopFlags.insert(sid)
        onChange?()
    }

    // MARK: 展示内容

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        guard let a = a, let b = b else { return a == nil && b == nil }
        return (a as AnyObject).isEqual(b)
    }

    private static func json(_ v: Any?) -> String {
        guard let v = v, JSONSerialization.isValidJSONObject(v),
              let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: d, encoding: .utf8) else { return v.map { "\($0)" } ?? "" }
        return s
    }

    /// 要做的动作，只由工具类型和它的参数决定，不用 Claude 的话：它可能说“先确认一下再删”，命令里却已经带 rm
    static func action(tool: String, input: Any?) -> String {
        let d = (input as? [String: Any]) ?? [:]
        func file() -> String {
            let p = (d["file_path"] as? String) ?? (d["notebook_path"] as? String) ?? ""
            return p.isEmpty ? "" : " " + Words.show((p as NSString).lastPathComponent)
        }
        switch tool {
        case "Bash", "PowerShell": return "运行命令"
        case "Edit", "MultiEdit", "NotebookEdit": return "改文件" + file()
        case "Write": return "写文件" + file()
        case "WebFetch":
            let host = (d["url"] as? String).flatMap { URL(string: $0)?.host } ?? ""
            return host.isEmpty ? "打开网页" : "打开网页 " + Words.show(host)
        default: return Words.show(tool)
        }
    }

    static func note(tool: String, input: Any?) -> String {
        guard tool == "Bash" || tool == "PowerShell", let s = (input as? [String: Any])?["description"] as? String else { return "" }
        return Words.show(s, max: 400)
    }

    /// 要批准的内容，完整给出（气泡里可滚动），不截断
    static func describe(tool: String, input: Any?) -> String {
        guard let d = input as? [String: Any] else { return json(input) }
        func str(_ k: String) -> String? { d[k] as? String }
        switch tool {
        case "Bash":
            guard let cmd = str("command") else { return json(input) }
            var out = cmd           // 自带的说明单独写在命令上面（见 note）
            let rest = d.filter { !["command", "description"].contains($0.key) }
            if !rest.isEmpty { out += "\n\n# 其他参数：\n" + json(rest) }
            return out
        case "Write":
            guard let path = str("file_path") else { return json(input) }
            let content = str("content") ?? ""
            return "写入文件：\(path)\n（共 \(content.count) 个字符）\n\n" + content
        case "Edit":
            guard let path = str("file_path") else { return json(input) }
            var out = "修改文件：\(path)"
            if (d["replace_all"] as? Bool) == true { out += "\n（全部替换）" }
            out += "\n\n—— 原文 ——\n" + (str("old_string") ?? "") + "\n\n—— 改成 ——\n" + (str("new_string") ?? "")
            return out
        default:
            return json(input)
        }
    }
}
