import AppKit

/// 把“添加宠物”、示例宠物、欢迎窗口接到应用上。
extension AppDelegate {
    var sampleID: String {
        guard let s = JobPaths.samplePet, let o = JobFile.readJSON(s.appendingPathComponent("pet.json")) else { return "" }
        return o["id"] as? String ?? ""
    }

    /// 能不能“用照片做一只”：应用包里（或自测指定的地方）有制作工具才行
    var canMakePets: Bool { jobs.paths.skill != nil }

    @objc func showAddPet() {
        guard canMakePets else { return }
        if addPetWindow == nil {
            let w = AddPetWindow(center: jobs)
            w.onSample = { [weak self] in self?.installSample() }
            w.petImage = { [weak self] id in self?.bigThumb(id) }
            w.hasAbout = { [weak self] p in self.map { $0.hasAbout(p, job: $0.madeJobs()[p.id]) } ?? false }
            w.pet = { [weak self] id in self?.pets.first { $0.id == id } }
            addPetWindow = w
        }
        addPetWindow?.jobChanged()
        addPetWindow?.show()
    }

    @objc func sampleFromMenu() {
        if let err = installSample(), !debugOn {
            let a = NSAlert()
            a.messageText = "没放成"
            a.informativeText = err
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
    }

    func showWelcome() {
        if welcomeWindow == nil {
            let w = WelcomeWindow()
            w.canAddPet = canMakePets
            w.onSample = { [weak self] in self?.installSample() }
            w.onAddPet = { [weak self] in self?.showAddPet() }
            w.onConnect = { [weak self] done in
                guard let self = self else { return }
                self.runHookTool(["install"]) { code, out in
                    self.refreshHookStatus()
                    if code == 0 { self.hookStatus = "installed interactive" }
                    done(code == 0, out)
                }
            }
            w.connected = { [weak self] in self?.hookStatus.hasPrefix("installed") ?? false }
            w.hasPets = { [weak self] in !(self?.pets.isEmpty ?? true) }
            w.sampleImage = { JobPaths.samplePet.flatMap { AppDelegate.firstFrame(of: $0, side: 88) } }
            w.onClosed = { [weak self] in self?.defaults.set(true, forKey: "welcomeDone") }
            welcomeWindow = w
        }
        welcomeWindow?.canAddPet = canMakePets
        welcomeWindow?.show()
    }

    /// 把应用自带的示例宠物放进素材文件夹并放上桌面。返回出错的话（nil = 好了）
    func installSample() -> String? {
        guard let src = JobPaths.samplePet else { return "这一版应用里没带示例宠物" }
        let id = sampleID
        guard !id.isEmpty else { return "示例宠物读不了" }
        if pets.contains(where: { $0.id == id }) {
            setPet(id, on: true)
            return nil
        }
        let bad = PackImport.validate(pack: src, expectID: id)
        if !bad.isEmpty { return bad.joined(separator: "；") }
        do { _ = try PackImport.install(pack: src, id: id, petsDir: jobs.paths.pets) } catch { return "\(error)" }
        return adoptNewPet(id) ? nil : "应用加载不了示例宠物"
    }

    /// 素材文件夹里新来了一只：加载它、放上桌面（别的猫不动）。返回是否真的加载到了
    func adoptNewPet(_ id: String) -> Bool {
        if !pets.contains(where: { $0.id == id }) {
            guard let p = Pet.load(dir: jobs.paths.pets.appendingPathComponent(id, isDirectory: true)), p.id == id else { return false }
            pets.append(p)
        }
        if controllers[id] == nil { setPet(id, on: true) }
        syncAll()
        return controllers[id] != nil
    }

    /// 一只宠物待机的第一帧，放大一点的头像（完成页用）
    func bigThumb(_ id: String) -> NSImage? {
        AppDelegate.firstFrame(of: jobs.paths.pets.appendingPathComponent(id, isDirectory: true), side: 144)
    }

    static func firstFrame(of dir: URL, side: Int) -> NSImage? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("pet.json")), let m = try? JSONDecoder().decode(PetManifest.self, from: d),
              let r = m.rows.first(where: { $0.state == "idle" }) else { return nil }
        let cell = (r.cell?.count == 2) ? r.cell! : m.cell
        let cols = r.columns ?? m.columns
        let file = r.sheet != nil ? (r.sheet2x ?? r.sheet!) : (m.spritesheet2xPath ?? m.spritesheetPath)
        var url = dir.appendingPathComponent(file)
        if !FileManager.default.fileExists(atPath: url.path) { url = dir.appendingPathComponent(r.sheet ?? m.spritesheetPath) }
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        guard cell.count == 2, cols > 0, size > 0, size < 40_000_000,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let k = CGFloat(img.width) / CGFloat(cols * cell[0])
        let row = CGFloat(r.sheet != nil ? 0 : (r.row ?? 0))
        guard let cut = img.cropping(to: CGRect(x: 0, y: row * CGFloat(cell[1]) * k, width: CGFloat(cell[0]) * k, height: CGFloat(cell[1]) * k).integral) else { return nil }
        return NSImage(cgImage: cut, size: NSSize(width: side, height: side * cut.height / max(cut.width, 1)))
    }

    // MARK: 气泡上的“正在做：<名字>”

    /// 这个文件夹是不是哪个制作任务的（在里面开着的会话就是在做宠物的那个 agent）
    func makingPet(in dir: String) -> Project? {
        let base = jobs.paths.jobs.resolvingSymlinksInPath().path + "/", at = URL(fileURLWithPath: dir, isDirectory: true).resolvingSymlinksInPath().path + "/"
        guard at.hasPrefix(base), let id = at.dropFirst(base.count).split(separator: "/").first.map(String.init) else { return nil }
        return Project(key: "job:" + id, name: Job(dir: jobs.paths.job(id)).map { "制作“\($0.petName)”" } ?? "制作宠物")
    }

    /// 挂在哪只猫上：手上会话最少的那只，定下来就不换（那只猫下场了再换）
    func jobHostID() -> String? {
        guard jobs.active else { jobHost = nil; return nil }
        if let h = jobHost, controllers[h] != nil { return h }
        jobHost = controllers.keys.sorted().min { sessions.sessions(forPet: $0).count < sessions.sessions(forPet: $1).count }
        return jobHost
    }

    func jobRow() -> BubbleRow? {
        guard jobs.active, let j = jobs.job else { return nil }
        let need = jobs.needsYou
        var r = BubbleRow(sid: "job:" + j.id, kind: need ? "waiting" : "working", rank: need ? 5 : 1)
        let head = "正在做：\(j.petName)"
        r.dot = need ? .orange : jobs.halted == nil && jobs.snap.held == nil ? .running : .gray
        r.name = head
        r.doing = jobs.stepLine + (need ? "，点这里打开" : "")
        if need { r.status = "等你" }
        return r
    }

    // MARK: 自测入口（只在 CATPETS_DEBUG=1 时路由到这里）

    func debugAddPet(_ path: String, _ q: [String: String]) -> Data? {
        func json(_ o: Any) -> Data? { try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) }
        let dark = q["dark"] == "1"
        switch path {
        case "/debug/addpet/open":
            showAddPet()
        case "/debug/addpet/form":
            showAddPet()
            addPetWindow?.debugForm(name: q["name"], species: q["species"], style: q["style"], notes: q["notes"])
        case "/debug/addpet/photo":
            showAddPet()
            if let p = q["path"] { addPetWindow?.addPhotos(p.components(separatedBy: "|").map { URL(fileURLWithPath: $0) }) }
        case "/debug/addpet/tag":
            addPetWindow?.debugTag(Int(q["i"] ?? "") ?? 0, q["view"] ?? "")
        case "/debug/addpet/goto":
            showAddPet()
            addPetWindow?.debugGoto(q["stage"] ?? "form")
        case "/debug/addpet/start":
            addPetWindow?.debugStart(source: q["source"] ?? "auto")
        case "/debug/addpet/prepare":
            addPetWindow?.debugPrepare()
        case "/debug/addpet/answer":
            // 只收问题里真有的选项：写错了不替用户交一个空回答
            guard let ask = jobs.snap.question, let c = q["choice"], ask.options.contains(where: { $0.id == c }) else { return json(["error": "没有这个选项"]) }
            jobs.answer(ask.id, choice: c, text: q["text"] ?? "")
        case "/debug/addpet/choose":
            addPetWindow?.debugChoose(q["choice"] ?? "")
        case "/debug/addpet/agent":
            addPetWindow?.debugAgent(q["kind"] ?? "")
        case "/debug/addpet/text":
            addPetWindow?.debugSetText(q["text"] ?? "")
        case "/debug/addpet/plans":
            // 提问页的图怎么摆：画的和照片各 0 到 6 张、几种比例、宽松和收紧两种高度全算一遍
            var out: [[String: Any]] = []
            let shapes: [[CGFloat]] = [[0.4], [0.5], [0.67], [0.75], [1], [1.3], [1.5], [2], [1.3, 0.67], [0.67, 1.3]]
            let shots: [[CGFloat]] = [[1], [0.67], [0.56], [1.5], [1.78], [0.67, 1.5], [0.56, 1, 1.78]]
            func mean(_ z: [NSSize]) -> Double { z.isEmpty ? 0 : Double(z.map { ($0.width * $0.height).squareRoot() }.reduce(0, +)) / Double(z.count) }
            func wide(_ z: [NSSize], _ per: Int) -> CGFloat {        // 真按一排几张摆出来有多宽
                var most: CGFloat = 0
                for i in stride(from: 0, to: z.count, by: per) {
                    let row: [CGFloat] = z[i..<min(i + per, z.count)].map { $0.width }
                    most = max(most, row.reduce(0, +) + CGFloat(row.count - 1) * PicturePlan.gap)
                }
                return most
            }
            for limit in [Room.roomy.pics, Room.tight.pics] {
                for n in 0...6 {
                    for m in 0...6 where n + m > 0 {
                        for shape in n == 0 ? [shapes[0]] : shapes {
                            for shot in m == 0 ? [shots[0]] : shots {
                                let p = PicturePlan(made: (0..<n).map { shape[$0 % shape.count] }, photos: (0..<m).map { shot[$0 % shot.count] }, width: 552, height: limit)
                                let one = wide(p.made, p.madePer), two = wide(p.photos, p.photoPer)
                                out.append(["made": n, "photos": m, "shape": shape.map { Double($0) }, "shot": shot.map { Double($0) }, "limit": Double(limit), "height": Double(p.size.height),
                                            "width": Double(p.stacked ? max(one, two) : one + two + (n > 0 && m > 0 ? PicturePlan.between : 0)), "drawn": mean(p.made), "photo": mean(p.photos),
                                            "per": [p.madePer, p.photoPer], "stacked": p.stacked, "sizes": p.made.map { [Int($0.width), Int($0.height)] }, "photoSizes": p.photos.map { [Int($0.width), Int($0.height)] }])
                            }
                        }
                    }
                }
            }
            return json(out)
        case "/debug/addpet/picture":
            return json(["error": addPetWindow?.debugPicture(Int(q["i"] ?? "") ?? -1) ?? "没有窗口"])
        case "/debug/addpet/drop":
            if let n = q["need"], let p = q["path"] { return json(["error": jobs.dropImage(URL(fileURLWithPath: p), need: n) ?? ""]) }
        case "/debug/addpet/cancel":
            jobs.cancel()
        case "/debug/addpet/delete":
            jobs.deleteJob()
        case "/debug/addpet/resume":
            return json(["result": "\(jobs.resume())"])
        case "/debug/addpet/dismiss":
            jobs.dismiss()
        case "/debug/addpet/detail":
            addPetWindow?.debugToggleDetail()
        case "/debug/addpet/press":
            return json(["error": addPetWindow?.debugPress(q["text"] ?? "") ?? "没有窗口"])
        case "/debug/addpet/manual":
            addPetWindow?.debugRedoManual()
        case "/debug/addpet/swap":
            addPetWindow?.debugSwap()
        case "/debug/addpet/back":
            addPetWindow?.debugBack()
        case "/debug/addpet/unphoto":
            addPetWindow?.debugRemovePhoto(Int(q["i"] ?? "") ?? 0)
        case "/debug/addpet/removable":
            return json(removablePets().map { p -> [String: Any] in
                let a = question(p)
                return ["id": p.id, "title": a.title, "text": a.text, "box": a.box ?? "", "job": p.job?.lastPathComponent ?? ""]
            })
        case "/debug/addpet/removepet":
            let e = removePet(q["pet"] ?? "", photos: q["photos"] == "1")
            return json(["error": e.map { $0.title + "。" + $0.text } ?? ""])
        case "/debug/addpet/sample":
            addPetWindow?.debugSample()
        case "/debug/addpet/quit":
            DispatchQueue.main.async { NSApp.terminate(nil) }       // 和菜单里的“退出”走同一条路
        case "/debug/addpet/resets":
            // 额度那句话认出来是什么时候、界面上怎么写
            func day(_ k: String) -> Date { q[k].flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0) } ?? Date() }
            let d = JobStop.resetTime(q["words"] ?? "", after: day("at"))
            return json(["at": d?.timeIntervalSince1970 ?? 0, "text": d.map { JobStop.when($0, now: day("now")) } ?? ""])
        case "/debug/addpet/howto":
            let h = Preflight.updateCodex(q["path"] ?? "")
            return json(["how": h.how, "command": h.command])
        case "/debug/addpet/retryimport":
            jobs.retryImport()
        case "/debug/addpet/jobcheck":
            return json(["bad": JobCheck.check(URL(fileURLWithPath: q["dir"] ?? ""))])
        case "/debug/addpet/skillcheck":
            return json(["missing": SkillCheck.missing(URL(fileURLWithPath: q["dir"] ?? ""))])
        case "/debug/addpet/close":
            addPetWindow?.window.performClose(nil)
        case "/debug/addpet/render":
            showAddPet()
            if q["fresh"] == "1" { addPetWindow?.debugRebuild() }
            return addPetWindow.flatMap { WindowShot.png($0.window, dark: dark) }
        case "/debug/addpet/state":
            var o = jobs.debugState()
            o["window"] = addPetWindow?.debugState() ?? NSNull()
            o["pets"] = pets.map { $0.id }
            o["onDesktop"] = controllers.keys.sorted()
            o["jobHost"] = jobHost ?? NSNull()
            o["jobRow"] = jobRow().map { ["title": $0.name, "subtitle": $0.doing, "kind": $0.kind, "compact": $0.name] } ?? NSNull()
            o["welcomeDone"] = defaults.bool(forKey: "welcomeDone")
            o["welcomeOpen"] = welcomeWindow != nil
            o["hookStatus"] = hookStatus
            return json(o)
        case "/debug/about/open":
            showAbout(q["pet"] ?? "")
        case "/debug/about/detail":
            petInfoWindow?.toggle()
        case "/debug/about/state":
            let v = petInfoWindow?.window.contentView
            return json(["title": petInfoWindow?.window.title ?? "", "texts": AddPetWindow.texts(in: v), "tips": AddPetWindow.tips(in: v), "primary": AddPetWindow.primaries(in: v), "height": Double(v?.frame.height ?? 0)])
        case "/debug/about/render":
            return petInfoWindow.flatMap { WindowShot.png($0.window, dark: dark) }
        case "/debug/welcome/open":
            showWelcome()
        case "/debug/welcome/sample":
            welcomeWindow?.doSample()
        case "/debug/welcome/connect":
            welcomeWindow?.doConnect()
        case "/debug/welcome/close":
            welcomeWindow?.window.performClose(nil)
        case "/debug/welcome/state":
            return json(["texts": AddPetWindow.texts(in: welcomeWindow?.window.contentView), "primary": AddPetWindow.primaries(in: welcomeWindow?.window.contentView)])
        case "/debug/welcome/render":
            guard let w = welcomeWindow else { return nil }
            w.rebuild()
            return WindowShot.png(w.window, dark: dark)
        case "/debug/hooks":
            // 只对临时配置文件生效（见 hookTarget）
            let sem = q["cmd"] ?? "status"
            runHookTool([sem]) { [weak self] _, _ in self?.refreshHookStatus() }
        default:
            return nil
        }
        return json(["ok": true])
    }
}
