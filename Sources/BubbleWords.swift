import Foundation

/// 气泡上的字从哪来：用户的话、交接说明、Claude 的话里各取哪一句。全部是纯计算，不读文件、不落盘、不写日志。
enum Words {
    // MARK: 遮掉和缩短

    private static let secretPatterns: [NSRegularExpression] = [
        "sk-[A-Za-z0-9_-]{16,}", "AIza[0-9A-Za-z_-]{30,}", "gh[pousr]_[A-Za-z0-9]{20,}", "github_pat_[A-Za-z0-9_]{20,}", "glpat-[A-Za-z0-9_-]{16,}",
        "xox[abeoprs]-[A-Za-z0-9-]{10,}", "A[KS]IA[0-9A-Z]{16}", "eyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}(\\.[A-Za-z0-9_-]*)?",
        "(?i:bearer)\\s+[A-Za-z0-9._~+/=-]{12,}",
        "(?<=://)[^\\s/:@]+:[^\\s/@]+(?=@)",
        "(?<![A-Za-z0-9])(?=[A-Za-z0-9+_-]*[0-9])(?=[A-Za-z0-9+_-]*[A-Za-z])[A-Za-z0-9+_]{32,}={0,2}",
    ].map { try! NSRegularExpression(pattern: $0) }
    /// “密码：xxxx”“token=xxxx”：留下名字，遮掉后面的值
    private static let namedSecret = try! NSRegularExpression(
        pattern: "((?i:password|passwd|secret|token|api[_-]?key|access[_-]?key)|密码|口令|密钥|令牌)(\\s*(?:[=:：]|是|为)\\s*)([A-Za-z0-9!@#$%^&*._~+/=-]{6,})")

    /// 像密钥的串换成三个点
    static func mask(_ s: String) -> String {
        if s.utf16.count < 10 { return s }
        var t = s
        for r in secretPatterns { t = r.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "•••") }
        return namedSecret.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "$1$2•••")
    }

    private static let absPath = try! NSRegularExpression(
        pattern: "(?<![\\w/.~:])(?:file://)?(?:~|/(?:Users|private|tmp|var|mnt|Volumes|home|opt|usr|etc|Library|Applications|System))(?:/[^\\s\"'“”‘’`，。；：？！,;:?!）)】\\]<>|]+)+/?")
    private static let quotedPath = try! NSRegularExpression(
        pattern: "([\"'“‘`])(?:file://)?(?:~|/(?:Users|private|tmp|var|mnt|Volumes|home|opt|usr|etc|Library|Applications|System))/([^\"'”’`\\n]*)([\"'”’`])")

    /// 绝对路径只留最后一节（文件名）
    static func shortPaths(_ s: String) -> String {
        guard s.contains("/") else { return s }
        func each(_ r: NSRegularExpression, _ t: String, _ f: (NSTextCheckingResult, NSString) -> String) -> String {
            let ns = t as NSString
            var out = "", at = 0
            for m in r.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: at, length: m.range.location - at)) + f(m, ns)
                at = m.range.location + m.range.length
            }
            return out + ns.substring(from: at)
        }
        let q = each(quotedPath, s) { m, ns in (ns.substring(with: m.range(at: 2)) as NSString).lastPathComponent }
        return each(absPath, q) { m, ns in (ns.substring(with: m.range) as NSString).lastPathComponent }
    }

    /// 看不见的控制字符、改变文字方向的字符一律去掉（免得文件名在标题里显示成别的样子）
    static func visible(_ s: String) -> String {
        var v = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            switch c.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: v.append(" ")
            case .format: continue
            default: v.append(c)
            }
        }
        return String(v)
    }

    /// 要显示的一段话的最后一道处理
    static func show(_ s: String, max n: Int = 200) -> String {
        let t = mask(shortPaths(visible(s))).split(whereSeparator: { $0 == " " }).joined(separator: " ")
        return t.count > n ? String(t.prefix(n - 1)) + "…" : t
    }

    // MARK: 分句

    private static func isEnd(_ c: Character) -> Bool { "。！？!?；;".contains(c) }

    /// 一行里的句子，和每句是不是说完整了（有句末标点）。英文句点后面跟空格、前面是字母时才算句末
    static func split(line raw: String) -> [(text: String, closed: Bool)] {
        let c = Array(raw)
        var out: [(String, Bool)] = [], start = 0, i = 0
        while i < c.count {
            let english = c[i] == "." && i > 0 && (c[i - 1].isLetter || c[i - 1] == "`" || c[i - 1] == ")") && i + 1 < c.count && c[i + 1] == " "
            if isEnd(c[i]) || english {
                while i + 1 < c.count, isEnd(c[i + 1]) || "”’」』）)\"".contains(c[i + 1]) { i += 1 }
                out.append((String(c[start...i]), true))
                start = i + 1
            }
            i += 1
        }
        if start < c.count { out.append((String(c[start...]), false)) }
        return out
    }

    /// 去掉 Markdown 记号、开头的“进展：”和句尾标点
    static func clean(_ s: String, keepQuestion: Bool = false) -> String {
        var t = s.replacingOccurrences(of: "\\[([^\\]\\n]+)\\]\\([^)\\n]*\\)", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        t = t.trimmingCharacters(in: .whitespaces)
        t = t.replacingOccurrences(of: "^(#{1,6}\\s+|>\\s*|[-*+•·]\\s+|\\d{1,2}[.、)）]\\s*)+", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "^(进展|进度|更新)[：:]\\s*", with: "", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespaces)
        while let l = t.last, "。！!；;：:，, ".contains(l) || (!keepQuestion && "？?".contains(l)) || (l == "." && !t.hasSuffix("..")) { t.removeLast() }
        return t
    }

    static func size(_ s: String) -> Int { s.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) } }
    static let minSentence = 6

    /// 整段话里的句子（代码块、表格不算）
    static func sentences(_ text: String, keepQuestion: Bool = false) -> [String] {
        var fence = false
        var out: [String] = []
        for l in text.split(whereSeparator: { $0.isNewline }) {
            let line = l.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { fence.toggle(); continue }
            if fence || line.hasPrefix("|") || line.hasPrefix("---") { continue }
            for s in split(line: line) {
                let t = clean(s.text, keepQuestion: keepQuestion)
                if t.contains(where: { $0.isLetter || $0.isNumber }) { out.append(t) }
            }
        }
        return out
    }

    // MARK: Claude 这一轮最近说完的一句（MessageDisplay 一段一段来）

    /// 按到达的分段拼句子，只记最后一句说完整、够长的。每段只处理新来的字，不反复重算整段话。
    struct Speech {
        private(set) var last: String?
        private var mid = ""
        private var next = 0
        private var waiting: [Int: (String, Bool)] = [:]
        private var tail = ""          // 当前这一行已经来了多少
        private var fence = false

        mutating func reset() { self = Speech() }
        /// 从会话记录里找回来的那一句
        mutating func seed(_ s: String) { last = last ?? s }

        /// 返回 true = 最近一句变了
        mutating func add(id: String, index: Int?, delta: String, final: Bool) -> Bool {
            let before = last
            if id != mid {
                closeLine()                                // 上一条消息没收到收尾也算说完
                mid = id; next = index ?? 0; waiting = [:]; tail = ""; fence = false
                if next < 3 { next = 0 }                   // 前几段可能只是晚到；中途才连上的从收到的那段开始
            }
            guard let i = index else { eat(delta, final); return last != before }
            if i < next { return false }                   // 重复的
            waiting[i] = (delta, final)
            // 钩子是各自异步发的，可能乱序：缺的那段等一会儿，攒到 4 段还没来就不等了
            while let (d, f) = waiting[next] ?? (waiting.count >= 4 ? jump() : nil) {
                waiting[next] = nil
                next += 1
                eat(d, f)
            }
            return last != before
        }
        private mutating func jump() -> (String, Bool)? {
            guard let k = waiting.keys.min() else { return nil }
            next = k
            return waiting[k]
        }
        private mutating func eat(_ d: String, _ final: Bool) {
            for c in d {
                if c.isNewline { closeLine() } else if tail.utf8.count < 8000 { tail.append(c) }
            }
            if final { closeLine() } else if !tail.isEmpty { take(closedOnly: true) }
        }
        private mutating func closeLine() {
            let t = tail.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { fence.toggle() } else { take(closedOnly: false) }
            tail = ""
        }
        private mutating func take(closedOnly: Bool) {
            let line = tail.trimmingCharacters(in: .whitespaces)
            if fence || line.isEmpty || line.hasPrefix("|") || line.hasPrefix("---") || line.hasPrefix("```") { return }
            for s in Words.split(line: line) where s.closed || !closedOnly {
                let t = Words.clean(s.text)
                if Words.size(t) >= Words.minSentence, t.contains(where: { $0.isLetter }) { last = t }
            }
        }
    }

    // MARK: 做完时取的话

    /// 第一句有内容的；它后面就是清单时，再取清单最外层前两条
    static func done(_ message: String) -> (first: String, points: [String]) {
        let (raw, points) = opening(message)
        return (forUser(raw), points)
    }

    /// 对派活的人说的，不是说给用户听的：回报已发到…、已回复到讨论串、讨论串保持打开、等用户看过…
    private static let courier = rx("^(并|也|且)?(已经?)?(把|将)?(这?次?的?)?(回报|汇报|结果|结论|报告|总结|说明|消息|进度)?(也|都)?(已经?)?(发|回复|回报|汇报|同步|回传|提交|发送|交)(到|给|回|在|至)了?.{0,8}(项目|讨论串|协调[者器]|主聊天|主会话|派活的?)"
        + "|^.{0,24}(已经?|都|也)(已经?|原样)*(发|回|回复|报告|汇报|同步)(到|给|回|在|进)了?.{0,4}(项目(?!负责|经理|群|组|目录|文件)|讨论串|线程|协调[者器]|主聊天|主会话|你的对话)"
        + "|^(这个|本|该)?(讨论串|线程).{0,4}(保持|还|仍|先|继续|不关|留).{0,4}|^(我)?(现在|先|接下来|停在这里)?等(着|待)?(用户|对方|协调[者器]|审)|^(结果|结论|总?(回报|汇报|报告))(都|也)?(已经?)?(回报|汇报|发出|发送|完成|发)了?$")
    private static let courierTail = rx("(，|、|并|且|后|再)+(也)?(已经?)?(把.{0,6})?(回复|回报|汇报|回帖|同步|发送|发|提交)(说明|(到|给|在|至)了?.{0,6}(项目|讨论串|线程|协调[者器]|主聊天|主会话).{0,3})$")
    private static let onlyDone = rx("^(我|这|本次|这次|只读)?[一两三四五六七八九十几\\d]*(件|项|步|条|个|部分|处)?(小?事|任务|工作|活|调查|核对|检查|排查|分析|问题)?(都|全部?|均|已经?|也)*(做|完|弄|搞|处理|办|跑|改|查|核对|检查|排查)?(完成|完|好|定|结束)了?$|^(all )?(done|finished|completed?)$")
    /// 说的是前一条回报，不是这件事
    private static let aboutReport = rx("^(另外?|又|还)?补发了|^上一条(里|的|回报|报告|消息)")
    private static let nothingDone = rx("^(全程|其他|其余|别的)?[^，,]{0,8}(没有?|未)(改|动|碰|安装|写)")
    /// “已回复：……”“第二件的报告已发出：……”“都已生成并汇报完毕”：只去掉说回报的那几个字
    private static let sentHead = rx("^[^，,：:]{0,10}(已经?(回复|回报|汇报)|(回报|报告|汇报)已经?(发出|发送)|已经?完成并(回报|报告|汇报))了?[：:]\\s*")
    private static let sentTail = rx("(并|，)(已经?|都)*(发|回复|回报|汇报|同步|回传|提交|发送|交)(到|给|在|至)了?[^，,：:。]{0,6}?(项目|讨论串|线程|协调[者器]|主聊天|主会话)(里|中|上)?了?(?=$|[，,：:。])|(并|，)(已经?|都)*(回报|汇报)(完毕|完成|完)?了?(?=$|[，,：:。])")
    static func forUser(_ raw: String) -> String {
        var s = raw
        for r in [sentHead, sentTail] {
            let t = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            if size(t) >= minSentence, t != s { s = t.trimmingCharacters(in: CharacterSet(charactersIn: "，,、 ")) }
        }
        let parts = s.components(separatedBy: CharacterSet(charactersIn: "，；"))
        if hit(courierTail, s) == nil, !parts.contains(where: { let c = $0.trimmingCharacters(in: .whitespaces); return hit(courier, c) != nil || hit(aboutReport, c) != nil || (parts.count > 1 && hit(onlyDone, c) != nil) }) { return hit(onlyDone, s) == nil ? s : "" }
        let kept = parts.map { c -> String in
            let t = c.trimmingCharacters(in: .whitespaces)
            if hit(courier, t) != nil || hit(aboutReport, t) != nil { return "" }
            return courierTail.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        }.filter { !$0.isEmpty && (parts.count == 1 || hit(onlyDone, $0) == nil) }
        let t = clean(kept.joined(separator: "，"))
        return hit(onlyDone, t) == nil ? t : ""
    }

    private static func opening(_ message: String) -> (first: String, points: [String]) {
        let all = sentences(message)
        guard let first = all.first(where: { size($0) >= minSentence }) ?? all.first else { return ("", []) }
        let lines = message.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var points: [String] = []
        if let h = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty && sentences($0).contains(first) }),
           let e = lines[h].trimmingCharacters(in: CharacterSet(charactersIn: " *`")).last, "：:".contains(e) {
            for l in lines[(h + 1)...] {
                if l.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                if l.range(of: "^([-*+•]|\\d{1,2}[.、)）])\\s*\\S", options: .regularExpression) != nil {
                    let t = clean(l)
                    if !t.isEmpty { points.append(t) }
                    if points.count == 2 { break }
                } else if !(l.first?.isWhitespace ?? false) { break }      // 清单结束
            }
        }
        return (first, points)
    }

    /// 会话名和任务都没有时拿来当粗体的：第一句有内容的结果。对派活方说的、只说做完了的、问候都跳过；太长在分句的地方断开
    static func result(_ message: String) -> String {
        for (i, s) in sentences(message).enumerated() where size(s) >= minSentence && hit(greeting, s) == nil {
            let t = forUser(s)
            // 后面的句子太短的多半是小标题
            if size(t) >= (i == 0 ? minSentence : 10), hit(onlyDone, t) == nil, hit(nothingDone, t) == nil { return Brief.clause(show(t)) }
        }
        return ""
    }

    private static let greeting = rx("^(你好|您好|嗨|哈喽|hi|hello|hey)([ ,，!！]*(there|呀|啊))?$|(有|还有|需要).{0,6}(什么|啥).{0,10}(帮|为你|为您|效劳|做的)|(需要|想要?).{0,4}(我|你|您).{0,4}(帮|做).{0,6}(什么|啥|吗)|随时(告诉|叫|跟|找)|准备好了$"
        + "|\\b(how|what) (can|may|could|should) (i|we) (help|do|assist|work on)|what would you like|what are we working on|anything else i can|let me know (what|if|how)|ready (to help|when you are)|^i'?m claude\\b|^我是 ?claude")
    /// 整段只是打招呼（“Hi! How can I help you today?”）：没干活，也不算在问你
    static func isGreeting(_ message: String) -> Bool {
        let all = sentences(message)
        return size(message) <= 160 && !all.isEmpty && all.allSatisfy { hit(greeting, $0) != nil }
    }
    /// 结尾那句是客套（“还有什么要我帮忙的吗？”），不是真的在问
    static func isCourtesy(_ s: String) -> Bool { hit(greeting, clean(s)) != nil }

    /// 最后那段话里真正在问的那一句
    static func question(_ message: String) -> String {
        let q = sentences(message, keepQuestion: true).filter { $0.hasSuffix("？") || $0.hasSuffix("?") }
        return q.last ?? opening(message).first
    }

    // MARK: 用户的话和交接说明

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let ack = rx("^(好的?|好吧|好呀|好啊|嗯+呢?|可以[啊的呀]?|行[啊吧]?|对[啊的]?|是的?|没错|继续吧?|ok(ay)?|yes|sure|go(?! ?[a-z])|谢谢|辛苦了?|收到|明白|那就这样|就这样|按你说的来?|你定吧?|都行)(?=$|[\\s，,。.！!～~、])[\\s，,。.！!～~、]*")
    /// 整句都是应答（“好的知道了”“没问题，就这么办”“looks good, thanks”）。只拿短句来比
    private static let reply = rx("^((好|行|嗯|额|哦|噢|对|是|可以|没问题|没错|知道|收到|明白|了解|懂|清楚|继续|接着|往下|开始|动手|搞|弄|做|来|走|上|冲|干|谢谢你?|感谢|多谢|辛苦|不错|挺好|很好|太好|真好|很?棒|牛|厉害|完美|赞|先?就?这样|那就这样|就?这么(办|定|做|来)|就?按(你|这个|上面|刚才)(说|写)?的?(来|做|办)|你(来?定|看着办|决定)|听你的|都行|都可以|随便|同意|确认|没事|没有?|不用|不需要|算|先不用|哈|呵|嘿"
        + "|ok(ay)?|yes|yep|yeah|sure|go( ahead| on)?|continue|keep going|thanks?( you)?|thx|no|nope|nice|great|good|perfect|cool|lgtm|looks good( to me)?|sounds good|please|proceed|got it|right|fine|that'?s (it|fine|all))[的了吧呀啊呢哦噢嘛啦]*[\\s，,。.！!～~、]*)+$")
    private static let progress = rx("(好|完|弄好|搞定|通|结束)了?(吗|没|么|没有)[？?]?$|(过|上|掉|出来|开始)了(吗|没|么|没有)[？?]?$|到哪(了|一?步)|怎么样了|什么进度|(进展|进度)(呢|如何|怎样|怎么样|到哪|[？?]?$)|还(需)?要多久|多久(能|可以|才能?)?(好|完|结束)|还在(跑|做|弄|改|看)(吗|么|呢)?[？?]?$|还没(好|完|弄好|做完|跑完)(吗|啊|呢)?[？?]?$|^(能不能|麻烦)?(搞|弄)?快一?点(吧|啊|吗)?[？?]?$"
        + "|\\b((are you|is (it|this|that)) (done|ready|finished)|done yet|any (progress|updates?|news)|how('?s| is) it going|how long|still running)\\b|^(status|eta)[？?]?$")
    private static let vague = rx("^(这|那|它)?(又|还是|都|到底)?(为什么|为啥|怎么)(又|还是|还|都|就)?(不行|不对|不可以|这样|会这样|回事|了|办|没反应|没用|不好使)?(了|啊|呢|呀)?[？?]?$")
    /// 说的是已经做过的事，不是要做的事
    /// 说原因、接着上一句说的半句，不是要做的事
    private static let aside = rx("^(因为|所以|但是?|不过|而且|然后你|也不)")
    private static let past = rx("^(我们?|你)?已经[^，,。；;]+了$")

    // MARK: 离开上下文看不看得懂（拿不准就当看不懂，宁可不写）

    /// 接着上一句说的开头。“那把导出改成 CSV”这种后面跟着完整的一件事，去掉“那”再用（见 lead）
    private static let opener = rx("^(也(?!许)|那(?![个些边种张份条次段])|那么|就是|然后|而且|并且|但是?|不过|因为|所以|其实|反正|或者|主要是|等会|等等|话说|对[了啊呀，,]|嗯|哦|噢|诶|哎|意思是|(我|你)的意思|我是(这么|这样|说|想)|我(在|就)?想的?是|(我|你)?(还|另外)?有(个|一个|几个|点)?(小)?(问题|疑问|想法)|[^，,。]{0,10}的话[，,]"
        + "|[^，,：:。]{0,12}补充[：:]|(so|and|but|because|also|then|well|hmm|i mean|btw)\\b)")
    private static let bridge = rx("^(?:那么?|然后|所以|另外)[，,]?\\s*(?=把|给|帮我|将)")
    /// 指着别处说的：“这个”“它”后面没跟是什么；“你说的”“我那条”“上次那样”
    private static let pointing = rx("(?<![\\p{L}])(这里|那里|这边|那边)(?=为|怎|是|有|没|不|会|要|能)|(?<![A-Za-z0-9_•] )(这个|那个|这些|那些|这样|那样|它们?|他们?|她们?|(?<![把将])[这那](?![个些里边样种张份条次段篇页句行款项位组套版轮步儿么时天周月年是两三几]))(?=$|[，,、：:是有对跟和也都能会要就不没到底咋啥为怎吗呢吧的])"
        + "|(我|你)(那|这)(条|个|些|边)|(你|我)(上次|刚才?|之前|前面|上面)?(说的|提的|看出|列的|发现的|手上|自己(起|启动|开)的)|手上(正在|的)|^(run|do|try|use|make) (it|this|that)\\b|那一小步|做同样的|^对应的|的[这那][份个条]|据此|(?<![”」])这一步$|^[他她它](?!们?的)|上面(说|那|这|几)|(上|前)一(条|句)(?!数据|记录)|照(上次|之前|刚才)"
        + "|^(why|how) (is|does|did|do|are|was) (this|that|it|these|those)( \\w+)?$")
    private static let recent = rx("刚才|刚刚|上次|之前")
    /// 接着上文的反问：“跟……有关系吗”“是一起的吗”
    private static let echo = rx("(有关系?|一起的?|一样的?|有影响|有必要|对|行|可以|够|算|是|好|用)(吗|嘛|么|吧)$|^(是|对|有|要|会|能)[^，,]{0,12}(吗|嘛|么)$")
    /// 泛泛的评价
    private static let verdict = rx("^(最|真正|更)?(重要|关键|值得|有用|好)[^，,]{0,8}的(是|就是)|^真正|(很|挺|尤其|特别|非常|比较|最|更|太|真)?(有用|有意思|有道理|值得(一?[试看])?|厉害|靠谱|不错|好用)(了|的)?$")
    /// 没说动什么：“补充到 issue”“改成流式的”“查清原因”
    private static let objectless = rx("^你?来?(看看|试试|弄弄)(呗|吧|啊|呀)?$|^(再|先|直接|顺便|都)?(补充|加|放|写|提|发|挪|移|搬|改|换|贴|记|存|传|合|转|拆)(一下)?(到|成|进|给|为|上)|^(从.{0,24}里)?(只|再|先)?(查清楚?|弄清楚?|搞清楚?|找出|找到|分析|排查|看看|确认)(一下)?(原因|情况|问题|结果)?$")
    /// 只说了什么时候做，没说做什么：“……测试通过后再执行”
    private static let waiting = rx("(?:通过|完成|结束|确认|同意|[好完过])了?(?:之|以)?(?:后|了)再(?:执行|动手|开始|继续|进行|做|动|说|弄|跑|装|上线|安装|发布)吧?$")
    /// 说的是已经发生的事。前面有动手的词、问为什么的不算
    private static let happened = rx("^(?!.{0,8}(?:把|将|用|为什么|为啥|怎么|如何|查|排查|复现|验证|修|改一))[^，,]{0,30}?(?:(?<!不)已经?(?!登录|登陆|有的?|知|选中|打开的)|刚刚?(?!开始|才|需)|(?:结果|报告|回复)[^，,]{0,4}(?:发到|发给|出来)|可以公布|不再是|会多一)|^[^，,]{0,12}(?:做|改|修|写|画|装|搬|跑|填|编|发|弄|打)(?:好|完)了")
    /// 明确的问题
    private static let asks = rx("(是|叫|填|写|选|有|干|放|存|讲|支持)(什么|啥)|什么(意思|区别|关系|时候|原因)|哪(个|些|里|儿|几)|多少|能不能|能否|可不可以|是不是|有没有|区别|(?<!是)吗$|\\b(what|which|where|when|who|can|does|is there)\\b")

    /// 去掉开头的“那”“另外”，后面是完整的一件事时
    static func lead(_ s: String) -> String {
        let s = s.replacingOccurrences(of: "^\\d{1,2}[.、)）]\\s*(?!\\d)", with: "", options: .regularExpression)
        guard let r = hit(bridge, s), r.length > 0 else { return s }
        let t = (s as NSString).substring(from: r.length)
        return t.count >= 5 ? t : s
    }
    static func isPast(_ s: String) -> Bool { hit(happened, s) != nil }
    static func isQuestion(_ s: String) -> Bool { hit(asks, s) != nil || hit(why, s) != nil || s.hasSuffix("？") || s.hasSuffix("?") }
    private static let why = rx("怎么|如何|为什么|为啥|咋|\\b(why|how)\\b")
    static func standsAlone(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: CharacterSet(charactersIn: " ，,。.？?！!…~～-—"))
        for r in [opener, pointing, verdict, objectless, happened, echo, waiting] where hit(r, s) != nil { return false }
        return !(isQuestion(s) && hit(recent, s) != nil)
    }
    /// 会话已经有名字时，灰字更严：一看就是让它动手的一句，不是问题、不是转述
    private static let imperative = rx("^(请|帮我|帮忙|麻烦|先|再|只|继续|接着|重新|直接|顺便|顺手|现在就?|一起)*(把|将|给|用|在 ?[^，,]{1,24}(里|上|中|下)|按|从|对|为|照|跟|和|到|逐)|^(请|帮我|帮忙|麻烦|先|再|只|继续|接着|重新|直接|顺便|顺手|现在就?|一起)*(?=(.{0,3}))")
    private static let loose = rx("同样|这次|那次|这一[步处轮]|上述|^用户|^你")
    static func isSure(_ s: String) -> Bool {
        guard isTask(s) || Brief.fits(s), !isQuestion(s), hit(loose, s) == nil else { return false }
        if hit(fault, s) != nil { return true }
        guard let head = hit(imperative, s), let act = hit(action, s) ?? Brief.act(s) else { return false }
        // 动手的词就在开头（“修一下…”“Fix the …”），或者由“把、给、用”领着
        let lead = (s as NSString).substring(with: head)
        return act.location <= head.length + 3 || (lead as NSString).length > 0 || act.location <= 4
    }
    private static let fault = rx("报错|出错|崩溃|闪退|卡住|卡死|错位|乱码|白屏|黑屏|超时|打不开|连不上|不显示|不生效|用不了|没反应|\\b(crash(es|ed)?|broken|fails?|failing)\\b")
    /// 动手的词。能当名词用的那些：前面是“的 / 这个 / 这次”，或者后面跟着“的、得、了”时不算（“你的分析我没看懂”“生成的图不好看”）
    private static let action = rx("(?<![的个次])(运行|启动|重启|执行|部署|发布|安装(?!包)|升级|更新(?!日志|时间|频率)|同步|迁移|合并|导入|导出|下载|上传|对比(?!度)|比较(?=[^，,。]*(和|跟|与|哪))|分析|总结|翻译|解释|研究|调研|设计|测试(?!环境|数据|结果|报告)|验证(?!码)|复现|优化|重构|清理|配置(?!文件|项|里)|接入|提交(?!记录|历史|信息)|回退|回滚|生成|转换|转成|检查|实现|调整|整理|统计|评估|梳理|排查|备份|恢复|创建|新建|搜索|评审|审查|规划|讨论|准备|替换|更换|隐藏|放大|缩小|对齐|标注|收集|抓取|拉取|校对|核对|汇总|归档|制定|制作|开发(?!版|环境|者|机|分支)|搭建|集成|预览|打印|拆分|合成|起草|撰写|查询|裁剪|适配|兼容|封装|压缩|润色|介绍|统一|支持|撤销|禁用|启用|开启|关闭)(?!的|得|了|过|完)|"
        + "(?<![等停了我])一下(?!子)|改成|改一|改得(?![不很太挺真])|改掉|改回|改为|改用|改(?=[A-Za-z0-9 ]*[A-Za-z0-9]|[《“「])|把.+(改|换|压|降|弄|做|挪|移|搬|放|删|加|写|调|变|去掉|拆|合)|给.+(加|写|做|换)|修[一好复掉个这那两三四五六七八九十几\\d]|查[清查这那出]|加[一上个入]|增加|新增(?!或|和|、)|删[掉除]|去掉|去除|写[一个成份篇]|写(?=测试|单测|文档|脚本|代码|注释|方案|[A-Za-z ]*[A-Za-z])|重写|换[成个掉上回]|重命名|改名|(移|搬|挪)(到|走|除|开|出|进|过来|回)|拆(成|分|开|掉|出)|放到|接着做|"
        + "接上|画[一个张出成]|调[小大高低]|做[一成个份进出]|出[一个份版](?!问题|错)|跑(个|通|测试|单测|评测|全量|起来|[A-Za-z ]*[A-Za-z])|建[一个立]|发[一给到个]|抽[成出]|试试|帮我|帮忙|看看|讲讲|说说|搭[一建]|找[一出到下个]|列[出一个]|补[上充全]|停[掉止]|关掉|打开|算[一出]|"
        + "怎么|如何|为什么|为啥|"
        + "报错|出错|崩溃|闪退|卡住|卡死|卡顿|糊了|花了|歪了|错位|乱码|丢了|没反应|没了|不见了|打不开|点不[了动开]|连不上|登不[上了]|不显示|不生效|不能用|用不了|太[小大慢快长短暗亮]了|(不|没)(出来|更新|响应)|白屏|黑屏|超时|"
        + "(?<!\\b(the|this|that|your|its|my) )\\b(fix|add|remove|delete|write|update|upgrade|rename|refactor|implement|check|debug|explain|create|make|build|run|start|restart|stop|launch|deploy|install|uninstall|release|publish|migrate|sync|merge|split|import|export|download|upload|compare|analy[sz]e|design|draw|verify|validate|reproduce|optimi[sz]e|clean|configure|set ?up|commit|revert|roll ?back|generate|move|translate|test|review|find|search|show|list|change|replace|convert|summari[sz]e|investigate|look (at|into)|take a look|help me|why|how|crash(es|ed)?|broken|fails?|failing|bug)\\b")
    private static func hit(_ r: NSRegularExpression, _ s: String) -> NSRange? { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))?.range }

    /// 光秃秃的动手指令，没说动什么（“跑一下”“提交吧”“run it”“try again”）：前面有话时不顶替，什么都没有时才拿它当标题
    private static let bare = rx("^(请|麻烦|帮我|帮忙|那|那就|就|再|先|直接|现在|顺便|重新|都|全部?)*(跑|运行|启动|重启|执行|部署|发布|上线|安装|升级|更新|同步|迁移|合并|合|提交|推送?|导出|导入|下载|上传|测试?|验证|检查|查|看|看看|改|修|修复|修改|优化|重构|清理|整理|调整|生成|实现|写|加|删|删除|去掉|换|试|试试|来|回滚|回退|撤销|恢复|编译|构建|打包|停|停掉|关掉|打开|总结|分析|解释|翻译)(一下|下|一遍|一次|一把|看看|试试)?了?(吧|啊|呀|呗|哈)?$"
        + "|^((please|just|now|then|ok|let'?s) )*(run|start|restart|stop|deploy|ship|release|publish|install|update|upgrade|sync|merge|commit|push|test|check|verify|fix|build|try|retry|do|redo|undo|revert|rerun|send|review|clean|format)( (it|this|that|them|all|again|now|up|please|everything|one more time|once more))+$")
    static func isBare(_ s: String) -> Bool {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.count <= 24, hit(reply, t) != nil { return false }
        while let r = hit(ack, t), r.location == 0, r.length > 0 { t = (t as NSString).substring(from: r.length) }
        return t.count <= 24 && hit(bare, t) != nil && hit(reply, t) == nil
    }

    /// 去掉开头的应答；剩下的是短应答或催进度就返回 nil
    static func isContent(_ s: String) -> Bool { body(s) != nil }
    static func isLimit(_ s: String) -> Bool { hit(limits, s) != nil }
    private static func body(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.count <= 24, hit(reply, t) != nil { return nil }
        while let r = hit(ack, t), r.location == 0, r.length > 0 { t = (t as NSString).substring(from: r.length) }
        if t.count < 4 || hit(progress, t) != nil || (t.count <= 24 && hit(reply, t) != nil) { return nil }
        return t
    }

    /// 看得出要做什么的一句。应答、催进度、只说感受的都不算
    static func isTask(_ s: String) -> Bool {
        guard let t = body(s).map(lead), !isBare(s), hit(vague, t) == nil, hit(past, t) == nil, hit(aside, t) == nil, standsAlone(t) else { return false }
        return hit(action, t) != nil || (hit(asks, t) != nil && size(t) >= 8)
    }

    private static func inner(_ p: String, _ re: String) -> [String] {
        let r = try! NSRegularExpression(pattern: re)
        let ns = p as NSString
        return r.matches(in: p, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: $0.numberOfRanges - 1)) }
    }

    /// 信封里属于用户自己的话：从别处（手机、讨论串）发来的那条消息。交接里引用的用户原话不算：常是接着别的话说的半句
    private static func fromUser(_ p: String) -> [String] {
        isForwarded(p) ? inner(p, "<message\\s[^<>]*trigger=\"true\"[^<>]*>([\\s\\S]*?)</message>") : []
    }
    /// 从讨论串、手机转来的一条用户的话
    static func isForwarded(_ p: String) -> Bool { p.contains("<wake") && !isHandoff(p) }

    private static func brief(_ part: String, always: Bool = false) -> Brief.Found? {
        guard let p = TaskTitle.scrub(part), !TaskTitle.isMachine(String(p.drop { $0.isWhitespace }.prefix(80))) else { return nil }
        return Brief.read(p.split(whereSeparator: { $0.isNewline }).map { TaskTitle.stripAttachments(String($0)) }.joined(separator: "\n"), always: always)
    }

    /// 用户说的、像任务的那一句；一句都没有返回 nil
    static func task(prompt: String) -> String? {
        if prompt.utf16.count > 200_000 || isHandoff(prompt) { return nil }
        for part in [prompt] + fromUser(prompt).reversed() {
            // 一条条列步骤的指令：标题要说这份活是什么，步骤和收尾动作都不算
            if let b = brief(part) {
                if let t = b.title.flatMap({ TaskTitle.finish($0) }) { return t }
                continue
            }
            for s in TaskTitle.lines(prompt: part) where isTask(s) {
                if let t = TaskTitle.finish(Brief.trim(lead(body(s) ?? s))) { return t }
            }
        }
        return nil
    }

    private static let limits = rx("^不(?!显示|生效|见了|能|会|是|对|够|该|同)|^(?:不用|不模拟|不打开|不截|不弹|不联网|不发|不删|不占|不跑|不编|不读|不写|别|只写|只动|只改|只读地|只停|不允许|允许)|一次(?:只|一)|(?:不变|照旧)$|约束|不要|不许|不得|不能|不装|不碰|不动|不改|禁止|必须|只能|先读|请先|除非|照旧|优先级|注意|源码|路径|位置在|(?:仓库|目录|文件夹)(?:是|在) ?|在 ?[“\"/~]|由.+(写|转|给|定)|coordinator|session")

    /// 这条是别的会话写来的交接说明，不是用户自己发的
    static func isHandoff(_ p: String) -> Bool { p.contains("<relay") || p.contains("<note>") || p.contains("<cross-session-message") }

    /// 交接说明（另一个会话写来的 <note> 等）里最早一句像任务的话，原话，只会截短。里面引用的用户原话一律不用
    static func handoff(prompt p: String) -> String? {
        guard p.utf16.count <= 200_000, isHandoff(p) else { return nil }
        return fromNote(p)
    }
    /// 还是手上那件事，只是接着说（“第 4 条有答案了”“换一下先后”“再收一轮尾”）：里面的话离开上文看不懂，原来的任务不换
    private static let sameJob = rx("^[^，,。：:]{0,16}小?补充(说明)?[：:]|第 ?[一二三四五六七八九十\\d]+ ?[条项件].{0,4}(答案|定了|回复了)|换一下(先后|顺序)|再?收一?[轮个]尾|边界和上一?[轮次条]")
    /// 明显换了一件事：取不出要做什么时也不留原来的
    private static let otherJob = rx("^\\W{0,2}(任务|新任务)[：:】]|新的?一件|另一件[事活]|换一?件|计划改了|改做|先停下|插一?件|做完后[，,]?接着做|接下来(做|[一两三四五六七八九十\\d几])|请独立")
    private static func opens(_ p: String, _ r: NSRegularExpression) -> Bool {
        guard isHandoff(p), let note = inner(p, "<note>([\\s\\S]*?)</note>").last else { return false }
        return hit(r, String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))) != nil
    }
    static func isSameJob(_ p: String) -> Bool { opens(p, sameJob) }
    static func isOtherJob(_ p: String) -> Bool { opens(p, otherJob) }
    private static func fromNote(_ p: String) -> String? {
        var parts = inner(p, "<note>([\\s\\S]*?)</note>")
        if parts.isEmpty { parts = inner(p, "<(relay|cross-session-message)(?:\\s[^<>]*)?>([\\s\\S]*?)</\\1>") }
        for part in parts.reversed() {
            let bare = part.replacingOccurrences(of: "<([A-Za-z][\\w.-]*)(\\s[^<>]*)?>[\\s\\S]*?</\\1\\s*>", with: "\n", options: .regularExpression)
            let steps = brief(bare) != nil
            if let t = brief(bare, always: true)?.title.flatMap({ TaskTitle.finish($0) }) { return t }
            if steps { continue }
            for s in sentences(bare) where !Brief.unreadable(s) {
                var t = s.replacingOccurrences(of: "^(【[^】]*】|[（(][^）)]*[）)]|[一二三四五六七八九十]{1,2}、)\\s*", with: "", options: .regularExpression)
                t = t.replacingOccurrences(of: "^(所以|另外|然后|现在就|现在|请|麻烦)[，,]?", with: "", options: .regularExpression)
                guard hit(limits, t) == nil, isTask(t) else { continue }
                let u = Brief.short(t)
                if Brief.fits(u), let out = TaskTitle.finish(u) { return out }
            }
        }
        return nil
    }
}

/// 应用中途重启后，把已经开着的会话的标题找回来：只读钩子事件里给的那一个会话记录文件的结尾，一次。
/// 只取用户的话和 Claude 最近一句；结果只放内存。任何一步不对就当没有，不报错。
enum TranscriptTail {
    struct Found { var task: String?; var handoff: String?; var said: String?; var turnStart: Date?
        var calls: [(tool: String, input: [String: Any], cwd: String)] = []     // 最近几次用工具，按先后（认总文件夹里在动哪个项目用）
    }
    static let maxBytes = 512 * 1024
    static var reads = 0            // 自测用

    /// 自测实例可以把允许的目录指到别处
    private static var root: String {
        let env = ProcessInfo.processInfo.environment
        if env["CATPETS_DEBUG"] == "1", let r = env["CATPETS_TRANSCRIPTS"], !r.isEmpty { return r }
        return (NSHomeDirectory() as NSString).appendingPathComponent(".claude/projects")
    }

    /// 文件必须在 ~/.claude/projects/ 下面，路径上没有 .. 和符号链接，是当前账号的普通文件
    static func open(_ path: String) -> Int32? {
        let base = root
        guard path.hasPrefix(base + "/"), path.hasSuffix(".jsonl"), !path.split(separator: "/").contains("..") else { return nil }
        guard let realBase = realpath(base, nil) else { return nil }
        defer { free(realBase) }
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        guard String(cString: real) == String(cString: realBase) + path.dropFirst(base.count) else { return nil }
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid() else { close(fd); return nil }
        return fd
    }

    static func read(_ path: String) -> Found? {
        guard let fd = open(path) else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > 0 else { return nil }
        let n = min(Int(st.st_size), maxBytes), from = Int(st.st_size) - n
        var buf = Data(count: n)
        let got = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress, n, off_t(from)) }
        guard got > 0 else { return nil }
        reads += 1
        var lines = buf.prefix(got).split(separator: 10)
        if from > 0, !lines.isEmpty { lines.removeFirst() }        // 第一行多半是半截
        return parse(lines)
    }

    private static func text(_ o: [String: Any]) -> String {
        guard let m = o["message"] as? [String: Any] else { return "" }
        if let s = m["content"] as? String { return s }
        return ((m["content"] as? [[String: Any]]) ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
    }

    /// 从后往前看，够了就停
    private static func parse(_ lines: [Data.SubSequence]) -> Found {
        var f = Found()
        let user = Data("\"user\"".utf8), claude = Data("\"assistant\"".utf8), last = Data("\"last-prompt\"".utf8)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var sameTurn = true, titled = false
        var ended = false, forwarded = false        // 手里那句是转来的话；它和更早那份交代之间，Claude 说完过一轮没有
        let tool = Data("\"tool_use\"".utf8)
        for l in lines.reversed() {
            guard l.range(of: user) != nil || l.range(of: claude) != nil || l.range(of: last) != nil,
                  let o = (try? JSONSerialization.jsonObject(with: Data(l))) as? [String: Any], (o["isSidechain"] as? Bool) != true else { continue }
            switch o["type"] as? String {
            case "assistant":
                if (o["message"] as? [String: Any])?["stop_reason"] as? String == "end_turn" { ended = true }
                if f.calls.count < 16, l.range(of: tool) != nil {
                    let items = ((o["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
                    for c in items.reversed() where c["type"] as? String == "tool_use" {
                        f.calls.append((c["name"] as? String ?? "", c["input"] as? [String: Any] ?? [:], o["cwd"] as? String ?? ""))
                    }
                }
                if sameTurn, f.said == nil { f.said = Words.sentences(text(o)).last { Words.size($0) >= Words.minSentence } }
            case "user":
                if (o["isCompactSummary"] as? Bool) == true { continue }
                let t = text(o)
                if t.isEmpty { continue }                       // 工具结果
                if sameTurn {
                    sameTurn = false
                    f.turnStart = (o["timestamp"] as? String).flatMap { iso.date(from: $0) }
                }
                if titled { break }
                if Words.isHandoff(t) {                         // 更早的话都不算了；接着说手上那件事的，再往前找
                    let h = Words.handoff(prompt: t)
                    if forwarded, ended || h == nil { titled = true; break }
                    let mine = h != nil && !Words.isSameJob(t)
                    if mine { f.handoff = h; f.task = nil }
                    titled = mine || (h == nil && Words.isOtherJob(t))
                } else if forwarded { titled = true }
                else if (o["isMeta"] as? Bool) != true || t.contains("<wake") {
                    f.task = Words.task(prompt: t)
                    forwarded = f.task != nil && Words.isForwarded(t)
                    ended = false
                    titled = f.task != nil && !forwarded
                }
            case "last-prompt":
                if !titled, f.task == nil, let p = o["lastPrompt"] as? String, !p.hasSuffix("…"), !Words.isHandoff(p) {
                    f.task = Words.task(prompt: p)
                    forwarded = f.task != nil && Words.isForwarded(p)
                    titled = f.task != nil && !forwarded
                }
            default: continue
            }
            if titled, !sameTurn, f.calls.count >= 16 { break }
        }
        f.calls.reverse()
        return f
    }
}
