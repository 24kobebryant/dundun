import Foundation

/// 本机设置。平时就是系统的 UserDefaults；
/// 设了 CATPETS_PREFS=<文件路径> 时改存到那个文件（开发版自测用，不碰正式版的设置）。
final class Prefs {
    static let shared = Prefs()
    private let file: URL?
    private var dict: [String: Any] = [:]
    private let ud = UserDefaults.standard

    private init() {
        if let e = ProcessInfo.processInfo.environment["CATPETS_PREFS"], !e.isEmpty {
            let u = URL(fileURLWithPath: e)
            file = u
            if let d = try? Data(contentsOf: u),
               let o = (try? PropertyListSerialization.propertyList(from: d, options: [], format: nil)) as? [String: Any] {
                dict = o
            }
        } else {
            file = nil
        }
    }

    private func save() {
        guard let f = file, let d = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) else { return }
        try? d.write(to: f, options: .atomic)
    }

    func object(forKey k: String) -> Any? { file == nil ? ud.object(forKey: k) : dict[k] }
    func string(forKey k: String) -> String? { object(forKey: k) as? String }
    func double(forKey k: String) -> Double { (object(forKey: k) as? NSNumber)?.doubleValue ?? 0 }
    func bool(forKey k: String) -> Bool { (object(forKey: k) as? NSNumber)?.boolValue ?? false }
    func array(forKey k: String) -> [Any]? { object(forKey: k) as? [Any] }
    func stringArray(forKey k: String) -> [String]? { object(forKey: k) as? [String] }

    func set(_ v: Any?, forKey k: String) {
        if file == nil { ud.set(v, forKey: k); return }
        dict[k] = v
        save()
    }

    func removeObject(forKey k: String) {
        if file == nil { ud.removeObject(forKey: k); return }
        dict[k] = nil
        save()
    }
}

/// 应用显示给人看的名字（中文系统“蹲蹲”，英文系统“DunDun”）。在 build.sh 顶部定，这里只读。
let appDisplayName: String = {
    let b = Bundle.main
    if let n = b.localizedInfoDictionary?["CFBundleDisplayName"] as? String, !n.isEmpty { return n }
    if let n = b.infoDictionary?["CFBundleName"] as? String, !n.isEmpty { return n }
    return "蹲蹲"
}()
