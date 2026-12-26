import AppKit

/// 一个会话在气泡和菜单里写成什么字：哪个项目、叫什么、在做什么、状态、内容。怎么摆见 Bubble
extension AppDelegate {
    /// 每个会话显示的项目名；认不出的不在里面。撞名只在给进来的这些会话之间算
    func projectLabels(_ list: [Session]) -> [String: String] {
        var items: [String: Project] = [:]
        for s in list { if let p = s.project { items[s.id] = p } }
        return ProjectName.labels(items)
    }

    /// 菜单里一个会话叫什么：会话名或任务（项目名）；关了“气泡显示任务内容”就只写项目名
    func menuName(_ s: Session, _ names: [String: String]) -> String {
        let project = names[s.id] ?? ""
        let what = showTask ? (s.sessionName.isEmpty ? s.taskTitle : s.sessionName) : ""
        if what.isEmpty { return project.isEmpty ? "\(s.source.displayName) 会话" : project }
        let short = what.count > 24 ? String(what.prefix(23)) + "…" : what
        return project.isEmpty ? short : "\(short)（\(project)）"
    }

    func row(_ s: Session, project: String) -> BubbleRow {
        var r = BubbleRow(sid: s.id, kind: s.state.rawValue, rank: 0)
        r.project = project
        r.group = project.isEmpty ? "" : (s.project?.key ?? "")
        let background = s.background == true
        r.place = s.place
        r.canJump = r.place.exists
        content(s, background: background, into: &r)

        let title = showTask ? s.sessionName : "", task = showTask ? s.taskTitle : ""
        r.name = title.isEmpty ? task : title
        if !title.isEmpty, !task.isEmpty, !SessionName.same(title, task), Words.isSure(task) { r.task = task }
        if showTask, r.since != nil {
            r.doing = s.shown.doing
            if r.name.isEmpty {
                // 会话名和任务都没有：写做到哪（在改 X、在跑测试），用掉的不再写第二遍。Claude 的话只当进度，不当标题；
                // 还没动手就只写项目名和状态，连项目都没有才写“思考中”
                let step = s.shown.file.isEmpty ? s.shown.step : "在改 \(s.shown.file)", thinking = step == Session.Shown().step
                if !thinking || project.isEmpty {
                    r.name = step
                    r.doing = r.doing == s.shown.step ? "" : r.doing
                }
            } else if r.doing.hasPrefix("在"), r.name.hasPrefix(r.doing.dropFirst()) || r.task.hasPrefix(r.doing.dropFirst()) { r.doing = "" }
        } else if r.name.isEmpty, showTask {
            if r.kind == "waiting" { r.name = r.head; r.head = "" }                       // 在问你：问题顶上来
            else if [.done, .finished, .background].contains(s.state), !s.interrupted, !r.isApproval, !s.stopping {
                r.name = Words.result(s.lastMessage)                                      // 做完了：第一句有内容的结果
                r.head = ""
            }
        }
        if !showTask || r.name.isEmpty {
            // 只写项目名和状态：项目名顶到粗体那一行，不再单占一行
            r.name = project.isEmpty ? s.source.displayName : project
            if showTask, !project.isEmpty { r.home = (r.group, project, "\(s.source.displayName) 会话") }
            r.project = ""
            r.group = ""
        }
        if let n = notes[s.id], n.until > Date() { r.note = n.text }
        if Set(sessions.sessions.values.map { $0.source.id }).count > 1 { r.task = r.task.isEmpty ? s.source.displayName : "\(s.source.displayName) · \(r.task)" }
        return r
    }

    /// 状态、内容和按钮。要批准的命令不管开没开“显示任务内容”都完整显示
    private func content(_ s: Session, background: Bool, into r: inout BubbleRow) {
        func say(_ status: String, _ head: String = "", _ dot: BubbleRow.Dot, rank: Int) {
            r.status = status
            r.head = head
            r.dot = dot
            r.rank = rank
        }
        /// 去那个会话的按钮，verb 是去做什么；后台会话只留上面的字
        func go(_ lines: [String], _ verb: String) {
            if background, lines.isEmpty { return }
            r.body = .go(lines: lines, title: background ? "" : r.place.title(verb))
        }
        if s.source.canApprove, let p = interactions.firstPermission(for: s.id) {
            r.kind = "approval"
            say("要批准", Interactions.action(tool: p.toolName, input: p.toolInput), .orange, rank: 6)
            r.body = .approval(id: p.id, note: p.note, detail: p.detail, more: interactions.permissionCount(for: s.id) - 1)
            return
        }
        if s.stopping {
            r.kind = "stopping"
            say("正在停止", "下次用工具前停下", .gray, rank: 1)
            return
        }
        // 回复框：字只进剪贴板，再切到终端，所以没有终端的后台会话、没人守着终端的非交互会话不给
        let canReply = bubblesOn && s.source.canReply && !s.nonInteractive && !background
        func reply(_ points: [String] = []) { if canReply || !points.isEmpty { r.body = .reply(canReply: canReply, points: points) } }
        func asking() { say("在问你", showTask ? Words.show(Words.question(s.lastMessage)) : "", .orange, rank: 5); reply() }
        switch s.state {
        case .quiet:
            r.dot = .gray
        case .working:
            r.dot = .running
            r.rank = 1
            r.since = s.turnStart
        case .approval:
            // 气泡里点不了的（关了“气泡里批准”、等太久、只能在终端里答的那种）：写清是什么，去终端点
            say("要批准", s.pendingTool.isEmpty ? (r.place.inClaude ? "在 Claude 里确认" : "在终端里确认") : Interactions.action(tool: s.pendingTool, input: s.pendingInput), .orange, rank: 6)
            go([], "确认")
        case .waiting:
            guard let q = s.question else { asking(); return }
            say("在问你", showTask ? Words.show(Words.question(q.text)) : "", .orange, rank: 5)
            var lines = showTask ? q.options.enumerated().map { "\($0.offset + 1). \(Words.show($0.element))" } : []
            if showTask, q.more > 0 { lines.append("后面还有 \(q.more) 个问题") }
            go(lines, "回答")
        case .done where s.asking, .finished where s.asking:
            r.kind = "waiting"
            asking()
        case .done, .finished:
            if s.interrupted { say("停下了", "", .gray, rank: 3); reply(); return }
            let d = showTask ? Words.done(s.lastMessage) : ("", [])
            say("做完了", Words.show(d.0), .green, rank: 3)
            reply(d.1.map { Words.show($0) })
        case .background:
            // 这轮说完了，但它自己起的后台任务、定时唤醒还在
            let n = s.backgroundCount
            say(n > 0 ? "后台还有 \(n) 件" : "到点接着做", showTask ? Words.show(Words.done(s.lastMessage).first) : "", .running, rank: 3)
            reply()
        case .failed:
            if let h = s.halt, let back = h.resets {
                // 登录账号的额度用完了，它自己写着什么时候恢复。一天以内的，终端里的 Claude Code 会等着、恢复后自己接着做（2.1.234 起），不用去处理；
                // 后台会话和要等一天以上的不会（2.1.358 试的），只写时间。颜色跟着“要不要你动手”走：会自己接着做的灰，恢复了还没动的橙
                let goesOn = !h.far && !background
                if h.wait == .over { say("额度恢复了", "还没接着做", .orange, rank: 4) }
                else { say("额度用完", "\(JobStop.when(back)) 恢复" + (goesOn ? "，一般会自己接着做" : ""), goesOn ? .gray : .red, rank: 4) }
                go([], "看看")
                return
            }
            say("出错", s.errorText, .red, rank: 4)
            go([], "处理")
        }
    }
}
