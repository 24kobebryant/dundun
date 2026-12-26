import Foundation

/// 点了一个会话，去哪里：
/// - 项目讨论串在这台电脑上开的：去 Claude 里的那个讨论串，话是在那儿说的
/// - 开在 Claude 桌面应用里的：去那边的这个会话
/// - 开在终端、编辑器里的：把那个应用带到前面。要再找到是哪个窗口，得有系统的“自动化”授权，没做
/// 两种链接都没写进官方文档，是照应用自己认的写法写的。哪天不认了，也只是把 Claude 带到前面、停在它原来那一页
struct Place: Equatable {
    static let claude = "com.anthropic.claudefordesktop"
    let bundle: String                     // 开它的应用
    let session: String                    // 在 Claude 桌面应用里的编号：local_…
    let project: String, thread: String    // 讨论串：项目 chan_…，讨论串 cmsg_…（记录里没有就只到项目）

    init(bundle: String = "", session: String = "", project: String = "", thread: String = "") {
        self.bundle = bundle
        self.session = Place.clean(session, "local_", 1...64, "-")
        self.project = Place.clean(project, "chan_", 6...120, "_")
        self.thread = Place.clean(thread, "cmsg_", 6...120, "_")
    }
    /// 编号都是从文件里读来的，要拼进链接：样子不对的一律不要
    private static func clean(_ id: String, _ prefix: String, _ length: ClosedRange<Int>, _ mark: Unicode.Scalar) -> String {
        let rest = id.unicodeScalars.dropFirst(prefix.count)
        let fine = id.hasPrefix(prefix) && length.contains(rest.count)
            && rest.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == mark }
        return fine ? id : ""
    }
    private var address: String { "claude.ai/code/project/" + project + (thread.isEmpty ? "" : "?thread=" + thread) }

    /// 有没有地方可去
    var exists: Bool { !bundle.isEmpty || inClaude }
    /// 在 Claude 桌面应用里（不是终端）
    var inClaude: Bool { bundle == Place.claude || !project.isEmpty || !session.isEmpty }
    /// 交给 Claude 桌面应用打开的链接；没有就只把应用带到前面
    var link: URL? { !project.isEmpty ? URL(string: "claude://" + address) : !session.isEmpty ? URL(string: "claude://code/continue?session=" + session) : nil }
    /// 没装桌面应用时，讨论串在网页上的地址
    var page: URL? { project.isEmpty ? nil : URL(string: "https://" + address) }
    /// 按钮和菜单上怎么写：去终端回复、去 Claude 回复
    func title(_ verb: String = "") -> String { inClaude ? "去 Claude" + (verb.isEmpty ? "" : " " + verb) : "去终端" + verb }
}
