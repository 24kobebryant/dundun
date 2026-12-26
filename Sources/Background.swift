import Foundation

/// 会话记录的开头，读一次取四样：是不是 Claude 项目的讨论串在这台电脑上开的后台会话、是哪个 Claude 项目、哪个讨论串、会话开在哪个文件夹。
/// 标记是每条消息顶层的 projectsSession: true；项目名在 prompt_snapshot 附件的系统提示里：Project: "名字" (id: `chan_…`)，讨论串在同一处的链接里：thread=cmsg_…。
/// 都是没有公开说明的内部格式，哪天没了就当成普通会话、按文件夹写。只看这几个字段，不看内容。
struct SessionHead {
    static let maxBytes = 1024 * 1024
    var background: Bool?          // true = 是；false = 已经有消息记录、上面没有标记；nil = 还没写到，看不出来
    var project: Project?
    var thread = ""
    var cwd = ""

    static func read(_ path: String) -> SessionHead {
        var out = SessionHead()
        guard let fd = TranscriptTail.open(path) else { return out }
        defer { close(fd) }
        var buf = Data(count: maxBytes)
        let got = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress, maxBytes, 0) }
        guard got > 0 else { return out }
        let head = buf.prefix(got)
        let mark = Data("\"projectsSession\"".utf8), snap = Data("\"prompt_snapshot\"".utf8)
        var seen = 0
        var parts = head.split(separator: 10, omittingEmptySubsequences: true)
        if head.last != 10, !parts.isEmpty { parts.removeLast() }            // 最后一行可能还没写完
        for l in parts {
            let shot = l.range(of: snap) != nil
            if out.background == true, !shot { continue }                    // 已经知道是后台会话，只剩找项目名
            if !shot, l.count > 64 * 1024, l.range(of: mark) == nil { continue }   // 很长的一行多半是贴的图
            guard let o = (try? JSONSerialization.jsonObject(with: Data(l))) as? [String: Any], let type = o["type"] as? String else { continue }
            if out.cwd.isEmpty, let c = o["cwd"] as? String { out.cwd = c }
            if (o["projectsSession"] as? Bool) == true { out.background = true }
            if shot, out.project == nil { (out.project, out.thread) = place(o) }
            if out.background == true { if out.project != nil { break }; continue }
            if type == "user" || type == "assistant" { seen += 1; if seen >= 3 { break } }
        }
        if out.background == nil, seen > 0 { out.background = false }
        if out.background != true { out.project = nil; out.thread = "" }
        return out
    }

    private static let line = try! NSRegularExpression(pattern: "^Project: \"(.{1,120})\" \\(id: `([A-Za-z0-9_-]{4,80})`\\)", options: [.anchorsMatchLines])
    private static let loose = try! NSRegularExpression(pattern: "^Project: \"([^\"\\n]{1,120})\"", options: [.anchorsMatchLines])
    private static let own = try! NSRegularExpression(pattern: "[?&]thread=(cmsg_[A-Za-z0-9_]{6,120})\\b")
    private static func place(_ o: [String: Any]) -> (Project?, String) {
        guard let a = o["attachment"] as? [String: Any], a["type"] as? String == "prompt_snapshot" else { return (nil, "") }
        let texts = (a["systemPrompt"] as? [Any])?.compactMap { ($0 as? String) ?? (($0 as? [String: Any])?["text"] as? String) } ?? [(a["systemPrompt"] as? String) ?? ""]
        // 写着别的讨论串的链接也可能有：只有一种编号时才算数
        var ids = Set<String>()
        for t in texts where t.contains("thread=cmsg_") {
            let ns = t as NSString
            for m in own.matches(in: t, range: NSRange(location: 0, length: ns.length)) { ids.insert(ns.substring(with: m.range(at: 1))) }
        }
        let thread = ids.count == 1 ? ids.first! : ""
        for t in texts where t.contains("Project: \"") {
            let ns = t as NSString, all = NSRange(location: 0, length: ns.length)
            if let m = line.firstMatch(in: t, range: all) {
                let n = Words.show(ns.substring(with: m.range(at: 1)), max: 60)
                if !n.isEmpty { return (Project(key: "claude:" + ns.substring(with: m.range(at: 2)), name: n, isClaude: true), thread) }
            }
            if let m = loose.firstMatch(in: t, range: all) {
                let n = Words.show(ns.substring(with: m.range(at: 1)), max: 60)
                if !n.isEmpty { return (Project(key: "claude:" + n, name: n, isClaude: true), thread) }
            }
        }
        return (nil, thread)
    }

    /// 从讨论串来的话都带这两种信封之一，用户自己打的不会。只用来决定“先等一下”，不用来下结论
    static func maybe(_ prompt: String) -> Bool { prompt.contains("<relay ") || prompt.contains("<wake ") }
}
