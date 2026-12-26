import Foundation

/// 多步指令（“只做下面几步：1. … 2. …”“任务：…约束：…”）里，哪一句是在说这份活是什么。
/// 步骤、约束、背景、收尾动作都不是任务；带 $D 这类变量的句子谁也看不懂，不用。只挑原话，只会截短。
enum Brief {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    /// 从头匹配上的那一段去掉；没匹配上返回 nil
    private static func after(_ r: NSRegularExpression, _ s: String) -> String? {
        guard let m = r.firstMatch(in: s, options: [.anchored], range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (s as NSString).substring(from: m.range.location + m.range.length)
    }
    private static func sub(_ s: String, _ r: NSRegularExpression, _ with: String) -> String {
        r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
    }

    private static let step = rx("^\\s*(?:\\d{1,2}(?:[.)）](?!\\d)|、)|步骤\\s*\\d{1,2}[：:.、]|Step \\d{1,2}[:.])\\s*")
    private static let bullet = rx("^\\s*[-*+•]\\s+")
    /// “一、…”“第二步，…”“【第一件：…】”“下一件，…”
    private static let section = rx("^\\s*(?:【|[一二三四五六七八九十]{1,3}、|第[一二三四五六七八九十\\d]+[步件](?:事)?[，,：:、]|下一[件步][，,：:])\\s*")
    private static let ruleWords = "约束|规则|限制|注意|说明|要求|背景|前提|排法|做法|改法|步骤|自测|出图|报告|汇报|保密|边界|范围"
    private static let ruleHead = rx("^(?:[^。；，,：:]{0,10}(?:\(ruleWords))[^。；，,：:]{0,6}|rules?|constraints?|background|context|notes?|steps?|requirements?)\\s*[：:】]")
    private static let ruleOnly = rx("^(?:[^。；，,：:]{0,4}(?:\(ruleWords))|rules?|constraints?|background|context|notes?|steps?|requirements?)\\s*$")
    private static let goal = rx("^(?:任务|目标|需求|要做的事?|task|goal|objective)\\s*(?:[：:]\\s*|$)")
    /// 目标写在一行中间：“用户定了 X。目标：…”
    private static let midGoal = rx("(?<=[。；;，,！!])\\s*(?:任务|目标)\\s*[：:]\\s*(?=\\S)")
    /// “用户同意按…改”“用户说：…”：去掉前缀，后面才是要做的事
    private static let userSaid = rx("^(?:用户|他|TA)(?:本人|刚才?|已经?|现在)*(?:同意|定了?|决定|确认|批准|要求|希望|说|想(?:知道|了解|弄清楚?|看|要)?|选了?|让我们?|要)(?:了|过)?[，,：:]?\\s*[“\"]?")
    /// 检查要求、要回答的问题；前面写了去查、去看的才是任务
    private static let asked = rx("^(?!.{0,8}(?:查|看|确认|验证|测|试|弄清|搞清|找|分析|研究|评估|check|see|find)).*(?:有没有|是否|是不是|能不能|会不会|对不对|正不正常|行不行|够不够|[在是]哪[里儿]?$|[吗？?]$)")
    private static let agreed = rx("^用户(?:本人|刚才?|已经?|现在)*(?:同意|批准|要求|希望)(?:了|过)?+(?![，,：:\\s]*\\d)[，,：:]?\\s*")
    /// 只剩半句：“字幕换行时”
    private static let dangling = rx("(?:的?时候?|之?[后前]|如果|因为)$")
    private static let readOnly = rx("^只读(?:地)?\\s*(?=[查看调检排找列比核对分统算])")
    /// 说的是这份指令本身，不是要做的事
    private static let meta = rx("也(?:可以|行)(?:$|[，,])|有(?:了)?答案|[，,]接着做$|[，,].{0,12}?以后[，,]|我(?:都|逐.{0,2})?看过|必过例子|的小?补充$|^等(?![比宽高距待]).{2,}(?:后|了)再|那边(?:已经?)?(?:确认|说)|(?:做|按|照)照?(?:下面|以下|这|步骤)[^，,。]{0,3}(?:[几些条件步]|\\d)|按步骤|(?:完成|查清楚?|弄清楚?|回答|处理)[^，,。]{0,2}[两三四五六七八九\\d]+ ?[件个处点](?:事|问题|小事)?$|以这条为准|这[两三几\\d][处件个条]$|^(?:本次|就)?[一两三四五六几\\d]+件小?事|^新的|(?:回报|报告|汇报).{0,6}即可$|^用户(?!名|体验|表|登录|列表|中心|头像|反馈|画像|协议|注册|管理|详情|信息|数据|页|端|侧)|^改?做下面|^以后|^第[一二三四五六七八九十\\d]+[件步项]|^照[^，,]{0,16}(?:步骤|说明)|^不(?:对|合|符)|步骤如下|如下$|^do (?:only )?(?:this|the following)|following steps|优先级|用户.{0,12}(?:同意|说|截图|原话)|^(?:这次|这一轮)?(?:只写|只动|只改)|原话|(?:收到|收下)$|^我(?!们)|理解为|[他她]以为|^[”’」』]|^[“「][^”」]*[”」]$|^(?:再)?(?:追加|加)[^，,：:]{0,3}[项条件步点个](?=$|[，,])|^再?补.{0,2}[条点]规则$|就[^，,]{0,4}了$|^可以[^，,]{1,12}了$|顺带|顺手做|写进.{0,8}报告|也可以|^只列|^(?:where (?:the|it|you)|for each|unless|until|once)\\b|^this is\\b|^补充?[一两三四五几\\d]+[条点项]|^\\S+(?: \\S+)?…$")
    /// 验收的标准（“内存不超过 250MB”），不是要做的事
    private static let criterion = rx("^(?!.{0,10}(?:把|将|压|降|控制|限制)).*(?:不超过|不低于|\\d ?[A-Za-z%]{0,3} ?(?:以内|以下|以上)$)")
    /// 收尾和有条件的步骤
    private static let closer = rx("^(?:发回来|做完|完成|结束|跑完|搬完|停完|装好|删完|画完|全部?做完|最后|之后|然后|再|退出码|如果|若|否则|失败|报告|汇报|回报|打包|先?读|先?看(?!看)|when (?:it|you|this)|if |after |finally|then )")
    /// 变量、命令、一截代码
    private static let code = rx("(?:^|\\s)-(?:[A-Za-z](?:\\s|$)|-[A-Za-z])|\\$\\{?[A-Za-z_(]|\\$\\d|%[A-Z_]+%|`|&&|\\|\\||(?:^|\\s)(?-i:[A-Z_]{1,20})=\\S|^[\"'{\\[<]")
    private static let nice = rx("^(?:很好|好的?|收到|没问题|可以|辛苦了?|谢谢)[，,。！!]\\s*")
    private static let doing = rx("[画做编装出跑改修写补试查问挑拍录算排走过][好完通]?\\s?[一两三四五六七八九十几\\d]|[补重]跑|走通|^做[^，,。]{2,}(?:验收|检查|对比|测试|调查|汇总)|实测|问.{1,24}(?:挑|意见|看图|评审)|挑(?:一遍|一下|出)?毛病|[移搬]文件|接着做|^(?:接着|继续)?[改做修写](?![法得动成为进版完好了])(?=[^，,。]{4,}[”」]$)|继续[^，,。]{2,}|取消|停掉|撤掉")
    private static let parens = rx("[（(][^（()）]*[)）]")
    private static let filler = rx("^(?:这一?(?:次|轮|回)(?:是)?|这是|请|麻烦|现在(?!就)|另外|所以|接着(?!做)|还有)[，,]?\\s*")
    /// 开头的归类：“只读调查：”“收尾：”“【任务】”。气泡一行就二十来个字，留给后面真正的事
    private static let label = rx("^(?:【[^】]{1,8}】\\s*|(?:只读)?(?:调查|排查|检查|收尾|补充|修复|新增|紧急|加急|加活|追加|再追加)\\s*[：:]\\s*)")
    /// 开头只是在说给哪个项目、哪个应用做：第一行已经写了项目。认得准的才去掉
    private static let owner = rx("^(?:你(?:现在)?在[^，,。]{0,14}[上里]\\s*(?=做|画|跑|查|改|写)|用户的[^，,。：:]{1,14}(?:项目|应用|网站|仓库|工具)\\s*[：:]\\s*|(?:给|为)(?:用户的)?[^，,。；“”「」]{0,10}(?:应用|项目|工具|网站|插件|小程序|软件)\\s*[“「][^”」]{1,14}[”」]\\s*(?:[（(][^）)]*[）)])?\\s*的?\\s*)")
    /// “按我那条消息的建议改《…》”：前面半句离开上下文看不懂，后面才是要做的事
    private static let perHint = rx("^按照?[^，,]{0,12}(?:我|你|上次|那条|这条|刚才)[^，,]{0,12}(?:说的|建议|要求|意见|做法|步骤)(?:来|去)?\\s*(?=[改写做修画补加删换])")
    /// 冒号前只是引子，后面才是要做的事
    private static let leadIn = rx("(?:一步|一件事|件事|几处|几点|一下|第 ?[一二三四五六七八九十\\d]+ ?[项步件条个](?:的.{1,4})?)$")
    private static let glue = rx("(?<=[A-Za-z0-9])(?=[里中下][^\\w]?[\\u3400-\\u9fff])")
    private static let place = rx("^在 ?[\\w./~-]+ ?里?")
    private static let script = rx("[\\w.-]+\\.(?:sh|py|js|ts|mjs|rb|command)\\b")

    static func isChinese(_ s: String) -> Bool { s.unicodeScalars.contains { $0.value >= 0x3400 && $0.value <= 0x9FFF } }
    /// 带变量、命令、代码的，或者只是收尾的一句：不能当标题
    static func unreadable(_ s: String) -> Bool { has(code, s) }

    private static func pieces(_ s: String, _ ends: String) -> [String] {
        var out: [String] = [], cur = ""
        let c = Array(s)
        // 括号里的标点不断句：“问一次（用户已同意；图是编的）。”是一句
        var inside = Set<Int>(), open: Int?
        for i in c.indices {
            if c[i] == "（" || c[i] == "(" { open = open ?? i } else if c[i] == "）" || c[i] == ")", let o = open { inside.formUnion(o...i); open = nil }
        }
        for i in c.indices {
            cur.append(c[i])
            if inside.contains(i) { continue }
            let dot = ends.contains("。") && c[i] == "." && i > 0 && (c[i - 1].isLetter || c[i - 1] == ")") && i + 1 < c.count && c[i + 1] == " "
            if ends.contains(c[i]) || dot { out.append(cur); cur = "" }
        }
        out.append(cur)
        return out.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
    private static func sentences(_ s: String) -> [String] { pieces(s, "。！？!?；;") }

    /// 太长时在分句的地方断开，不断在半个词上
    static func clause(_ s: String, _ n: Int = TaskTitle.maxChars) -> String {
        if s.count <= n { return s }
        let head = String(s.prefix(n + 1))
        if !isChinese(s) {
            let t = String(s.prefix(n - 1))
            let cut = t.range(of: " ", options: .backwards).map { String(t[..<$0.lowerBound]) } ?? t
            return cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:")) + "…"
        }
        if let i = head.indices.last(where: { "，,：:；;".contains(head[$0]) && head.distance(from: head.startIndex, to: $0) >= 8 }) {
            return String(head[..<i])
        }
        return String(s.prefix(n - 1)) + "…"
    }

    /// 三节以上的相对路径只留文件名（a/b/c.md → c.md）；日期不算
    private static let relPath = rx("(?<![\\w./~:-])[\\w.-]*[A-Za-z][\\w.-]*(?:/[\\w.-]+)+/([\\w.-]*[A-Za-z][\\w.-]*)")
    private static let openVerb = rx("^(?:弄清楚?|查清楚?|搞清楚?|确认|核实|看看|查查|查一下|看一下|检查|排查|分析|研究)[，,]\\s*")
    /// “弄清楚，……”：逗号前只有一个没说对象的动词。后面整句放得下就用后面的；放不下时第一个分句自己说得清才用，否则空着
    private static func object(_ s: String) -> String {
        guard let rest = after(openVerb, s) else { return s }
        if rest.count <= TaskTitle.maxChars { return fits(rest) ? rest : s.count <= TaskTitle.maxChars ? s : "" }
        let t = clause(rest)
        return !t.hasSuffix("…") && fits(t) && (Words.isQuestion(t) || Words.isSure(t)) ? t : ""
    }

    private static func tidy(_ raw: String, raw keep: Bool = false) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        s = Words.mask(Words.shortPaths(after(nice, s) ?? s))      // 先遮密钥、缩短路径，再数字数
        s = sub(s, relPath, "$1")
        if s.count > 24 || has(meta, s) { s = sub(s, parens, "") }
        s = sub(s.trimmingCharacters(in: .whitespaces), filler, "")
        if let r = after(label, s), r.count >= 5 { s = r }
        if keep { return s }
        if let r = after(userSaid, s), r.count >= 5 { s = sub(r.trimmingCharacters(in: .whitespaces), filler, "") }
        for r in [owner, perHint] { if let t = after(r, s), t.count >= 5 { s = t } }
        s = sub(s, readOnly, "")
        s = sub(s, glue, " ")
        return s.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "，,、：:—- 。.；;！!"))
    }

    /// 从第一个讲限制、讲位置的分句起都不要；一开头就是限制的，剩下空的
    private static func uptoLimits(_ s: String) -> String {
        var out = ""
        for x in pieces(s, "，,；;：") {
            if Words.isLimit(sub(x, place, "").trimmingCharacters(in: CharacterSet(charactersIn: "，,；;：: "))) { break }
            out += x
        }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "，,；;： "))
    }

    private static func ok(_ s: String) -> Bool {
        s.count >= 5 && !has(code, s) && !has(meta, s) && !has(criterion, s) && !has(closer, s) && !has(ruleHead, s) && !has(ruleOnly, s) && !has(asked, s) && Words.isContent(s) && Words.standsAlone(s)
    }
    private static func isWork(_ s: String) -> Bool { Words.isTask(s) || has(doing, s) }
    /// 能当标题的一件事
    static func fits(_ s: String) -> Bool { ok(s) && isWork(s) }
    static func act(_ s: String) -> NSRange? { doing.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))?.range }

    /// 一句话太长时：先去掉括号里的补充，再在分句的地方断开
    static func short(_ s: String) -> String { clause(tidy(s)) }

    /// 用户直接说的一句：后面“不要动……”那些不写
    static func trim(_ s: String) -> String { let t = object(uptoLimits(tidy(s))); if t.isEmpty, has(openVerb, tidy(s)) { return "" }; return t.count >= 5 ? clause(t) : short(s) }

    private static func pick(_ s: String) -> String {
        let t = object(uptoLimits(tidy(s)))
        // 一行放不下：冒号前自己就说清了要做什么的，用冒号前的；前面只是引子的，用后面的
        if t.count > 24, let i = t.firstIndex(of: "：") {
            let h = clause(String(t[..<i]))
            if h.count >= 6, ok(h), isWork(h), !has(leadIn, h) { return h }
            if t.count <= TaskTitle.maxChars { return t }
            let q = clause(String(t[t.index(after: i)...]))
            if ok(q), isWork(q) { return q }
        }
        return clause(t)
    }

    struct Found { var title: String? }
    /// 不是多步指令返回 nil；是的话 title 可能是空的（没有一句能用）
    /// always：别的会话交来的说明，只有一两句也按这里的规则挑
    static func read(_ text: String, always: Bool = false) -> Found? {
        let lines = text.split(whereSeparator: { $0.isNewline }).map { l -> String in
            var t = l.drop { $0 == " " || $0 == "\t" }
            if t.first == "#" { t = t.drop { $0 == "#" }.drop { $0 == " " } }
            return String(t)
        }.filter { !$0.isEmpty }
        guard lines.count >= (always ? 1 : 2) else { return nil }
        let steps = lines.indices.filter { after(step, lines[$0]) != nil }
        let bullets = lines.indices.filter { after(bullet, lines[$0]) != nil }
        func isRule(_ l: String) -> Bool { after(ruleHead, l) != nil || has(ruleOnly, l) }
        let heads = lines.indices.dropFirst().filter { isRule(lines[$0]) || after(section, lines[$0]) != nil }
        guard steps.count >= 2 || bullets.count >= 2 || !heads.isEmpty || always || after(goal, lines[0]) != nil else { return nil }
        let marked = Set(steps + bullets + heads)
        let size = text.count
        if size > 6000 { return Found(title: nil) }                    // 粘贴的长文
        // 1. “任务：…”
        for (i, l) in lines.enumerated() {
            guard var rest = after(goal, l) else { continue }
            if rest.isEmpty, i + 1 < lines.count, !marked.contains(i + 1) { rest = lines[i + 1] }
            if let s = sentences(rest).first { let t = pick(s); if ok(t) { return Found(title: t) } }
        }
        for l in lines {
            guard let r = midGoal.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)) else { continue }
            if let s = sentences((l as NSString).substring(from: r.range.location + r.range.length)).first { let t = pick(s); if ok(t) { return Found(title: t) } }
        }
        // 2. 开场白里说要做什么的那句
        var opening: [String] = []
        for l in lines[..<(marked.min() ?? lines.count)] { opening += isRule(l) ? Array(sentences(l).dropFirst()) : sentences(l) }
        // “用户同意按…改…”：同意的就是这份活
        for s in opening where after(agreed, tidy(s, raw: true)) != nil { let t = pick(s); if isWork(t), ok(t), !has(dangling, t) { return Found(title: t) } }
        for s in opening { let t = pick(s); if ok(t), isWork(t) { return Found(title: t) } }
        // 3. “第一步，…”这种小标题
        for i in heads where !isRule(lines[i]) {
            guard var t = after(section, lines[i]) else { continue }
            t = after(section, t) ?? t
            if let e = t.firstIndex(of: "】") { t = String(t[..<e]) }
            if isRule(t) { continue }
            for s in sentences(sub(t, parens, "")).prefix(2) { let u = pick(s); if ok(u), isWork(u) { return Found(title: u) } }
        }
        if size > 1500 { return Found(title: nil) }
        // 4. 第一个说得清的步骤，写明一共几件；第一步只是一条命令时写脚本的名字
        let zh = isChinese(text), n = steps.count
        func tag(_ t: String) -> String { n < 2 ? t : zh ? "\(t)，共 \(n) 件" : "\(t) (+\(n - 1) more)" }
        for i in steps.prefix(2) {      // 后面的步骤代表不了这份活
            guard let body = after(step, lines[i]), let s = sentences(body).first else { continue }
            let c = clause(uptoLimits(tidy(s)), 30)
            let t = (pieces(c, "：:").first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "：: "))
            if let lead = pieces(t, "，,").first, lead.trimmingCharacters(in: CharacterSet(charactersIn: "，, ")).count >= 5, ok(t), isWork(t) { return Found(title: tag(t)) }
            if i == steps.first {
                let next = i + 1 < lines.count && !marked.contains(i + 1) ? lines[i + 1] : ""
                for l in [lines[i], next] {
                    if let r = script.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)) { return Found(title: tag((zh ? "运行 " : "Run ") + (l as NSString).substring(with: r.range))) }
                }
            }
        }
        return Found(title: nil)
    }

    /// 多步指令里一句能当任务的都没有时，别的兜底也不许拿步骤、收尾动作和带变量的句子
    static func usableLine(_ s: String) -> Bool { after(step, s) == nil && !has(closer, s) && !has(code, s) }
}

/// 命令自己没有中文说明时，用看得懂的话写它在做什么。只按命令本身写，认不准就只写“在跑命令”。
enum CommandWords {
    /// 按没有引号的 && || ; | 和换行切成一条一条，每条再切成词（去掉引号）
    static func parse(_ command: String) -> [[String]] {
        var out: [[String]] = [], words: [String] = [], w = "", quoted = false
        var q: Character?
        let c = Array(command.prefix(4000))
        var i = 0
        func endWord() { if !w.isEmpty || quoted { words.append(w) }; w = ""; quoted = false }
        func endCommand() { endWord(); if !words.isEmpty { out.append(words) }; words = [] }
        while i < c.count {
            let ch = c[i]
            if let k = q {
                if ch == k { q = nil } else if ch == "\\", k == "\"", i + 1 < c.count { i += 1; w.append(c[i]) } else { w.append(ch) }
            } else if ch == "'" || ch == "\"" { q = ch; quoted = true }
            else if ch == "\\", i + 1 < c.count { i += 1; if !c[i].isNewline { w.append(c[i]) } }
            else if ch == "<", i + 1 < c.count, c[i + 1] == "<" { words.append("<<"); endCommand(); return out }   // 后面是整段内容，不看
            else if ch.isNewline || ch == ";" || ch == "|" || (ch == "&" && !(i > 0 && c[i - 1] == ">") && !(i + 1 < c.count && c[i + 1] == ">")) { endCommand() }
            else if ch == " " || ch == "\t" { endWord() }
            else { w.append(ch) }
            i += 1
        }
        endCommand()
        return out
    }

    private static func name(_ s: String) -> String { (s as NSString).lastPathComponent }
    private static func plain(_ s: String) -> String? {
        let n = name(s)
        guard !n.isEmpty, n.count <= 40, !n.contains(where: { "$`*?{}()<>=".contains($0) }) else { return nil }
        return Words.show(n)
    }
    /// (话, 要紧程度)：一行里有好几条命令时写最要紧的那条
    private static func one(_ input: [String]) -> (String, Int)? {
        var a = input
        while let f = a.first {
            if f.range(of: "^[A-Za-z_]\\w*=", options: .regularExpression) != nil || ["time", "nohup", "sudo", "env", "command", "exec", "caffeinate", "xcrun", "then", "do", "else", "if", "!", "(", "{"].contains(f) { a.removeFirst(); continue }
            if f == "nice" || f == "timeout" || f == "gtimeout" {
                a.removeFirst()
                while let x = a.first, x.hasPrefix("-") || Double(x.trimmingCharacters(in: CharacterSet(charactersIn: "smh"))) != nil { a.removeFirst() }
                continue
            }
            break
        }
        guard let f = a.first else { return nil }
        let cmd = name(f), rest = Array(a.dropFirst()), args = rest.filter { !$0.hasPrefix("-") }, first = args.first ?? ""
        func run(_ s: String) -> (String, Int) { plain(s).map { ("在运行 " + $0, 5) } ?? ("在跑命令", 1) }
        func look(_ files: [String]) -> (String, Int) { files.count == 1 && !name(files[0]).isEmpty ? (plain(files[0]).map { ("在看 " + $0, 3) } ?? ("在翻文件", 2)) : ("在翻文件", 2) }
        switch cmd {
        case "cd", "break", "continue", "return", "esac", "case", "select", "function", "echo", "printf", "export", "set", "source", ".", "true", "false", "pwd", "date", "test", "[", "[[", "read", "wait", "exit", "for", "while", "fi", "done", "tee", "sort", "uniq", "tr", "cut", "xargs", "column", "local", "unset", "umask", "trap": return nil
        case "sleep": return ("在等一会儿", 1)
        case "bash", "sh", "zsh", "python", "python3", "node", "ruby", "perl", "deno", "bun", "tsx", "ts-node":
            if let i = rest.firstIndex(of: "-m"), i + 1 < rest.count { return ["pytest", "unittest"].contains(rest[i + 1]) ? ("在跑测试", 8) : rest[i + 1] == "pip" ? ("在装依赖", 6) : run(rest[i + 1]) }
            if rest.contains("<<") || rest.contains("-c") || rest.contains("-e") || rest.contains("-") { return ("在跑一段脚本", 4) }
            if cmd == "bun", first == "test" { return ("在跑测试", 8) }
            return first.isEmpty ? ("在跑一段脚本", 1) : run(first)
        case "npm", "pnpm", "yarn":
            let v = first == "run" || first == "run-script" ? (args.count > 1 ? args[1] : "") : first
            if v == "t" || v.hasPrefix("test") { return ("在跑测试", 8) }
            if v.hasPrefix("build") { return ("在编译", 7) }
            if ["i", "install", "ci", "add"].contains(v) || (cmd == "yarn" && v.isEmpty) { return ("在装依赖", 6) }
            return v.isEmpty ? run(cmd) : first == v && ["ls", "view", "outdated", "audit", "config"].contains(v) ? ("在看依赖", 3) : run(v)
        case "npx": return ["jest", "vitest", "playwright", "mocha"].contains(first) ? ("在跑测试", 8) : first == "tsc" ? ("在编译", 7) : run(first.isEmpty ? cmd : first)
        case "pytest", "jest", "vitest", "mocha", "tox": return ("在跑测试", 8)
        case "make", "cargo", "go", "swift", "xcodebuild", "gradle", "gradlew", "mvn", "dotnet":
            if args.contains(where: { $0.lowercased().hasPrefix("test") }) { return ("在跑测试", 8) }
            if first == "run" { return ("在运行程序", 5) }
            if cmd == "make", !first.isEmpty, first != "all", first != "build" { return run(first) }
            return ["make", "xcodebuild", "gradle", "gradlew", "mvn"].contains(cmd) || first == "build" ? ("在编译", 7) : run(cmd)
        case "swiftc", "clang", "gcc", "cc", "tsc", "cmake", "ninja", "rustc": return ("在编译", 7)
        case "pip", "pip3", "brew", "gem", "poetry", "uv", "apt", "apt-get": return ["install", "add", "sync"].contains(first) ? ("在装依赖", 6) : run(cmd)
        case "git":
            var g = rest                                                             // git -C 目录 …
            while let x = g.first, x.hasPrefix("-") { g.removeFirst(); if x == "-C" || x == "-c", !g.isEmpty { g.removeFirst() } }
            switch g.first ?? "" {
            case "status", "diff", "show": return ("在看代码改动", 3)
            case "log", "blame", "reflog": return ("在看提交记录", 3)
            case "add", "commit": return ("在提交代码", 7)
            case "push": return ("在推送代码", 8)
            case "pull", "fetch": return ("在拉取代码", 6)
            case "clone": return ("在下载代码", 6)
            case "merge", "rebase", "cherry-pick": return ("在合并代码", 6)
            default: return ("在用 git", 3)
            }
        case "ls", "find", "tree", "du", "df", "stat", "wc", "file", "md5", "shasum", "md5sum", "fd": return ("在翻文件", 2)
        case "cat", "less", "more", "bat": return look(args)
        case "head", "tail": return look(args.filter { Int($0) == nil })
        case "sed":
            if rest.contains(where: { $0.hasPrefix("-i") }) { return ("在改文件", 6) }
            return look(Array(args.dropFirst()))
        case "awk", "jq": return look(Array(args.dropFirst()))
        case "grep", "rg", "ag", "egrep": return ("在搜文件内容", 3)
        case "rm", "rmdir", "trash": return ("在删文件", 6)
        case "mv": return ("在移动文件", 6)
        case "cp", "rsync", "ditto": return ("在复制文件", 5)
        case "mkdir", "touch": return ("在建文件", 1)
        case "tar", "zip", "unzip", "gzip", "gunzip": return ("在处理压缩包", 5)
        case "ps", "top", "lsof", "pgrep", "uptime", "vm_stat": return ("在看电脑状态", 3)
        case "kill", "pkill", "killall": return ("在停进程", 6)
        case "curl", "wget":
            let h = args.lazy.compactMap { $0.hasPrefix("http") ? URL(string: $0)?.host : nil }.first
            return (h.map { "在访问 " + Words.show($0, max: 60) } ?? "在访问网络", 5)
        default:
            return cmd.range(of: "^[A-Za-z][\\w.-]{1,30}$", options: .regularExpression) != nil ? run(cmd) : ("在跑命令", 1)
        }
    }

    static func say(_ command: String) -> String {
        var best: (String, Int)?
        for x in parse(command) { if let r = one(x), r.1 > (best?.1 ?? 0) { best = r } }
        return best?.0 ?? "在跑命令"
    }
}
