import AppKit

/// 删除宠物：菜单“宠物 → 删除宠物”。只删应用自己放进素材文件夹的三种：导入的、用照片做的、自带的示例。
/// 主人自己放进去的不列出来，也不删（要删就打开素材文件夹）。删之前确认一次；文件夹进废纸篓，别的宠物不受影响。
struct RemovablePet {
    enum Kind { case imported, made(job: URL), sample }
    let id: String, name: String, kind: Kind, dir: URL

    /// 制作时放进来的照片和画好的原图在哪；不是用照片做的、或者任务文件夹已经没了，就是 nil
    var job: URL? { if case .made(let u) = kind { return u } else { return nil } }

    /// 确认框里的话：删什么、去哪了、别的会不会受影响、还留着什么。out = 它现在在桌面上，others = 桌面上还有别的宠物
    func question(out: Bool, others: Bool) -> (title: String, text: String, box: String?) {
        let what = (out ? "它会从桌面上收走，" : "") + (out ? "文件夹放进废纸篓。" : "它的文件夹会放进废纸篓。")
        let rest = "别的宠物不受影响" + (out && others ? "，它手上的会话会交给它们。" : "。")
        switch kind {
        case .imported:
            return ("删除“\(name)”？", what + "你当初导入的原文件不动，" + rest, nil)
        case .made:
            return ("删除“\(name)”？", what + rest + "\n\n做它时放进来的照片和画好的原图还会留在这台电脑上。不想留就勾上下面这一项。", "照片和原图也放进废纸篓")
        case .sample:
            return ("删除示例宠物“\(name)”？", what + rest + "以后想要，菜单“宠物 → 放一只示例宠物”能再放回来。", nil)
        }
    }
}

extension AppDelegate {
    /// 现在能删的有哪些。只认素材文件夹里真的有、编号对得上的那个文件夹；符号链接不算
    func removablePets() -> [RemovablePet] {
        let root = jobs.paths.pets, imported = Dictionary(ImportedPet.all(in: root).map { ($0.id, $0.dir) }, uniquingKeysWith: { a, _ in a })
        let made = madeJobs(), sample = sampleID
        return pets.compactMap { p in
            guard !p.id.isEmpty, !p.id.contains("/"), !p.id.hasPrefix(".") else { return nil }
            let kind: RemovablePet.Kind
            if imported[p.id] != nil { kind = .imported } else if let j = made[p.id] { kind = .made(job: j) } else if p.id == sample { kind = .sample } else { return nil }
            let dir = root.appendingPathComponent(p.id, isDirectory: true)
            guard (try? FileManager.default.attributesOfItem(atPath: dir.path))?[.type] as? FileAttributeType == .typeDirectory,
                  JobFile.readJSON(dir.appendingPathComponent("pet.json"))?["id"] as? String == p.id else { return nil }
            return RemovablePet(id: p.id, name: Lacks.clean(p.displayName, max: 24), kind: kind, dir: dir)
        }
    }

    /// 菜单里的“删除宠物”；没有能删的就不出现
    func removeMenu() -> NSMenuItem? {
        let list = removablePets()
        guard !list.isEmpty else { return nil }
        let it = NSMenuItem(title: "删除宠物", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for p in list {
            let x = NSMenuItem(title: p.name + "…", action: #selector(removeFromMenu(_:)), keyEquivalent: "")
            x.target = self
            x.representedObject = p.id
            sub.addItem(x)
        }
        it.submenu = sub
        return it
    }

    func question(_ p: RemovablePet) -> (title: String, text: String, box: String?) {
        p.question(out: controllers[p.id] != nil, others: controllers.keys.contains { $0 != p.id })
    }

    @objc func removeFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let p = removablePets().first(where: { $0.id == id }) else { return }
        let ask = question(p)
        let a = NSAlert()
        a.messageText = ask.title
        a.informativeText = ask.text
        a.addButton(withTitle: "删除")
        a.addButton(withTitle: "取消")
        if let box = ask.box { a.showsSuppressionButton = true; a.suppressionButton?.title = box; a.suppressionButton?.state = .off }
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        if let e = removePet(id, photos: ask.box != nil && a.suppressionButton?.state == .on) {
            let b = NSAlert()
            b.messageText = e.title
            b.informativeText = e.text
            b.runModal()
        }
    }

    /// 真的删。返回没删成（或者没删全）时要告诉主人的话，nil = 好了。photos = 连做它的任务（照片、原图）一起
    func removePet(_ id: String, photos: Bool = false) -> (title: String, text: String)? {
        guard let p = removablePets().first(where: { $0.id == id }) else { return ("没有删除", "这只不是在\(appDisplayName)里做的或导入的，不能在这里删。") }
        do { try CodexInstall.discard(p.dir, beside: jobs.paths.pets) } catch { return ("没有删除", "文件挪不动，什么都没改。") }
        // 正开着的完成页、“关于它”说的就是这一只：一起收起
        if jobs.job?.petID == id, jobs.snap.phase == .done {
            if addPetWindow?.stage == .job { addPetWindow?.window.close() }
            if jobs.job?.petID == id { jobs.dismiss() }
        }
        if petInfoWindow?.pet?.id == id { petInfoWindow?.window.close() }
        forgetPet(id)
        defaults.removeObject(forKey: "pos." + id)
        if photos, let j = p.job {
            do { try CodexInstall.discard(j, beside: jobs.paths.pets) } catch { return ("宠物删了，照片和原图没挪动", "它们还在这里：\n\(j.path)") }
        }
        return nil
    }
}
