import Foundation

/// 气泡上写的“在做什么、多久了”，全部从钩子事件里现成的字段算，只放内存。哪个项目见 ProjectName，会话叫什么见 SessionName。
enum TaskTitle {
    static let maxChars = 40

    /// 从用户说的一句话里取一个能当标题的开头。不适合当标题的返回 nil（原来的标题留着，或者显示“某某 里的会话”）。
    /// 先清洗再选：附件引用和路径整段去掉，成对标签里的内容（系统提醒、任务通知、别的会话转来的信封）整段跳过，
    /// 然后逐行找第一句像人说的话。标题里任何时候都不会有绝对路径。
    static func from(prompt raw: String) -> String? {
        lines(prompt: raw, firstOnly: true).first.flatMap { finish($0) }
    }

    /// 清洗后像人说的话，一句一句按先后排。firstOnly = 只要第一行的第一句
    static func lines(prompt raw: String, firstOnly: Bool = false) -> [String] {
        guard let p = scrub(raw) else { return [] }
        var all: [String] = []
        for l in p.split(whereSeparator: { $0.isNewline }) {
            var line = stripAttachments(String(l))
            while let f = line.first, "#>*-•·@ \t".contains(f) { line.removeFirst() }
            line = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            if !line.isEmpty { all.append(line) }
        }
        // “1 可以”“2. 换个名字”：逐条回复的编号不要
        let no = "^\\d{1,2}(?:[.、)）]\\s*(?!\\d)|\\s+(?=[\\u3400-\\u9fff]))"
        if all.filter({ $0.range(of: no, options: .regularExpression) != nil }).count >= 2 { all = all.map { sub($0, no, "") }.filter { !$0.isEmpty } }
        guard let first = all.first else { return [] }
        // 机器写的开头：整条都不要
        if isMachine(first) { return [] }
        let long = all.reduce(0) { $0 + $1.count } > 1500                      // 粘贴的长文：只有开头一句短话才用
        var out: [String] = []
        for line in long ? [first] : all where isHuman(line) {
            // 第一句就够了（句子够长时）
            var parts: [String] = [], rest = Substring(line)
            while !rest.isEmpty {
                if let i = rest.indices.first(where: { "。！？!?；;".contains(rest[$0]) && rest.distance(from: rest.startIndex, to: $0) >= (firstOnly ? 6 : 1) }) {
                    parts.append(String(rest[..<i]))
                    rest = rest[rest.index(after: i)...]
                } else { parts.append(String(rest)); rest = "" }
            }
            if long, parts.count == 1, line.count > 60 { return [] }
            for s in firstOnly || long ? Array(parts.prefix(1)) : parts {
                let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "，,、：:—- "))
                if isHuman(t) { out.append(t) }
            }
            if firstOnly { break }
        }
        return out
    }

    /// 去掉代码块、机器塞进来的标签和里面的内容；斜杠命令、空的、太长的返回 nil
    static func scrub(_ raw: String) -> String? {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.isEmpty || p.utf16.count > 200_000 || isSlashCommand(p) { return nil }
        p = sub(p, "```[\\s\\S]*?(```|$)", "\n")                              // 代码块
        // 成对标签连里面的内容一起去掉（<tag …>…</tag>，嵌套的从里往外多做几遍）；没有收尾的机器标签从它开始全去掉
        for _ in 0..<6 {
            let q = sub(p, "<([A-Za-z][\\w.-]*)(\\s[^<>]*)?>[\\s\\S]*?</\\1\\s*>", "\n")
            if q == p { break }
            p = q
        }
        p = sub(p, "<(" + machineTags + ")(\\s[^<>]*)?>[\\s\\S]*$", "\n")
        p = sub(p, "</?[A-Za-z][\\w.-]*(\\s[^<>]*)?/?>", " ")                   // 剩下的零散标签
        return p
    }
    static func isMachine(_ firstLine: String) -> Bool { machineOpeners.contains { firstLine.hasPrefix($0) } }

    /// 一句话定稿成标题：遮掉像密钥的串，太长截断，最后查一遍没有绝对路径
    static func finish(_ s: String) -> String? {
        var t = Words.show(s, max: 400).trimmingCharacters(in: CharacterSet(charactersIn: "，,、：:—- "))
        if t.count > maxChars { t = String(t.prefix(maxChars - 1)) + "…" }
        return safe(t)
    }

    /// 最后一道检查：带绝对路径的不当标题
    static func safe(_ t: String) -> String? {
        if t.isEmpty || t.contains("/Users/") || t.contains(".claude/uploads") || t.contains("file://") { return nil }
        if t.range(of: "(^|[\\s\"'“‘@(（])(~|/(private|tmp|var|mnt|Volumes|home|opt|usr|etc|Library|Applications))/", options: .regularExpression) != nil { return nil }
        return t
    }

    /// 已知由程序塞进来的标签：没有收尾时从它开始都不算用户的话
    private static let machineTags = "system-note|system-reminder|task-notification|cross-session-message|coordinator-relay|relay|cited|note|untrusted-uploads|pasted_content|wake|project|message|command-name|command-message|command-args|local-command-stdout|local-command-stderr|local-command-caveat|bash-input|bash-stdout|bash-stderr|user-prompt-submit-hook|ci-monitor-event|side-sessions-event|tools-used-before-summary|function_results|result|output"
    private static let machineOpeners = [
        "The files listed here", "A message from this project", "[SYSTEM NOTIFICATION", "Another Claude session sent",
        "This session is being continued from a previous conversation", "[Request interrupted", "Caveat:", "Status check:",
        "The messages below are picked by", "The note below was written by", "The server wrote the rest of this relay",
        "Stop hook feedback", "PreToolUse:", "PostToolUse:", "UserPromptSubmit hook",
        "Your claude.ai usage limit has reset",          // 额度恢复后 Claude Code 自己接着做时填的
    ]
    private static let pathRoots = ["Users", "private", "tmp", "var", "mnt", "Volumes", "home", "opt", "usr", "etc", "Library", "Applications", "System", "bin", "dev"]

    private static func sub(_ s: String, _ pattern: String, _ with: String) -> String {
        s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
    }

    /// 斜杠命令（/clear、/model opus、/plugin:cmd）。以路径开头的人话（“/Users 这个目录怎么清”）不算
    private static func isSlashCommand(_ p: String) -> Bool {
        guard p.hasPrefix("/") else { return false }
        let word = String(p.dropFirst().prefix(while: { !$0.isWhitespace }))
        if word.isEmpty { return true }
        if word.contains("/") { return false }
        return !pathRoots.contains(word)
    }

    /// 去掉一行里的附件引用和路径，剩下的还是人话就能用
    static func stripAttachments(_ line: String) -> String {
        var l = line
        l = sub(l, "\\[(Image|Pasted text|Pasted|File|Attachment|Screenshot)[^\\]\\n]*\\]", " ")
        l = sub(l, "@\"[^\"\\n]*\"|@'[^'\\n]*'|@“[^”\\n]*”", " ")                                              // @"…"
        l = sub(l, "(?<![\\w/.~:])@(~|/(" + pathRoots.joined(separator: "|") + "))(/[^\\s\"'“”‘’，。；：？！,;?!）)】\\]]*)*", " ")   // @绝对路径
        l = sub(l, "\\S*\\.claude/uploads\\S*", " ")
        l = Words.shortPaths(l)                                                                                // 别的绝对路径只留文件名
        l = sub(l, "(?<![\\w/.~:])(~|/(" + pathRoots.joined(separator: "|") + "))/?(?=\\s|$)", " ")
        l = sub(l, "(?<![\\w/])@[\\w./~-]+", " ")                                                               // @相对路径
        return l.trimmingCharacters(in: .whitespaces)
    }

    /// 像不像人说的话：有中日韩文字就算；否则至少两个带字母的词。只有标点、编号、单个标识符或一串 id 的不算
    private static func isHuman(_ t: String) -> Bool {
        if t.unicodeScalars.contains(where: { ($0.value >= 0x2E80 && $0.value <= 0x9FFF) || ($0.value >= 0xAC00 && $0.value <= 0xD7AF) || ($0.value >= 0xF900 && $0.value <= 0xFAFF) }) {
            return true
        }
        let words = t.split(whereSeparator: { $0 == " " }).filter { w in
            let letters = w.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
            let digits = w.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
            // 一串 id（字母数字混着、带下划线或连字符的长串）不算词
            if digits > 0 && w.count >= 8 { return false }
            if w.contains("_") && w.count >= 12 { return false }
            return letters >= 1
        }
        return words.count >= 2
    }

    /// Claude 最后这段话是不是真的在问你。规则从严，宁可少催：
    /// 最后一段以问号结尾；或者最后一段是一组选项（列表），而它前面那一段以问号结尾。
    static func isAsking(_ message: String) -> Bool {
        let paras = message.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard let last = paras.last else { return false }
        if Words.isGreeting(message) || Words.isCourtesy(Words.question(last)) { return false }     // 问候、客套不算在问
        func endsWithQuestion(_ s: String) -> Bool {
            var t = Substring(s)
            while let l = t.last, "*_`~)）\"”’」』】 \t".contains(l) { t.removeLast() }
            return t.last == "?" || t.last == "？"
        }
        if endsWithQuestion(last) { return true }
        let lines = last.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }
        let isList = lines.count >= 2 && lines.allSatisfy { l in
            l.hasPrefix("- ") || l.hasPrefix("* ") || l.hasPrefix("• ") || (l.first?.isNumber == true && (l.dropFirst().hasPrefix(".") || l.dropFirst().hasPrefix("、") || l.dropFirst().hasPrefix(")")))
        }
        if isList, paras.count >= 2 { return endsWithQuestion(paras[paras.count - 2]) }
        return false
    }

    /// 自测：把“现在几点”往后拨多少秒（只影响气泡上的时长）
    static var clockOffset: TimeInterval = 0
    static var clock: Date { Date().addingTimeInterval(clockOffset) }

    /// 上面写的时长下一次变是什么时候：一小时以内每满一分钟变一次，再往后每满一小时、每满一天
    static func nextElapsedChange(since: Date, now: Date = TaskTitle.clock) -> Date {
        let s = now.timeIntervalSince(since)
        let unit: Double = s < 3600 ? 60 : (s < 86400 ? 3600 : 86400)
        return since.addingTimeInterval(((s / unit).rounded(.down) + 1) * unit)
    }

    /// 这一轮跑了多久
    static func elapsed(since: Date, now: Date = TaskTitle.clock) -> String {
        let s = Int(now.timeIntervalSince(since))
        if s < 60 { return "刚开始" }
        if s < 3600 { return "已 \(s / 60) 分钟" }
        if s < 86400 { return "已 \(s / 3600) 小时" }
        return "已 \(s / 86400) 天"
    }
}
