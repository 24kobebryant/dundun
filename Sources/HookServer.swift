import Foundation

/// 钩子脚本和应用之间的本地通道：一个 Unix 域套接字上的小 HTTP 服务。
/// 套接字放在 ~/Library/Application Support/CatPets/（目录 0700、套接字 0600），
/// 所以网页和其他账号的进程连不上；同账号的其他程序仍然连得上，这一点挡不住。
struct HookRequest {
    var method = ""
    var path = ""
    var headers: [String: String] = [:]
    var body = Data()
}

final class HookConnection {
    let fd: Int32
    let peerPid: pid_t
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var delivered = false
    private(set) var finished = false
    /// 我们还没回答，对端就先断开了（钩子超时或被结束）
    var onClose: (() -> Void)?
    fileprivate var onRequest: ((HookRequest, HookConnection) -> Void)?
    fileprivate var onFinish: ((HookConnection) -> Void)?

    fileprivate init(fd: Int32, peerPid: pid_t) {
        self.fd = fd
        self.peerPid = peerPid
    }

    fileprivate func start() {
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        s.setEventHandler { [weak self] in self?.readable() }
        s.resume()
        source = s
    }

    private func readable() {
        var tmp = [UInt8](repeating: 0, count: 65536)
        let n = read(fd, &tmp, tmp.count)
        if n > 0 {
            if delivered { return }           // 请求已经收完，多出来的内容不管
            buffer.append(contentsOf: tmp[0..<n])
            if buffer.count > 32 * 1024 * 1024 { finish(); return }
            if let req = HookConnection.parse(buffer) {
                delivered = true
                buffer = Data()
                onRequest?(req, self)
            }
        } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
            let cb = delivered ? onClose : nil
            finish()
            cb?()
        }
    }

    private static func parse(_ buf: Data) -> HookRequest? {
        let sep = Data([13, 10, 13, 10])
        guard let r = buf.range(of: sep) else { return nil }
        guard let text = String(data: buf.subdata(in: buf.startIndex..<r.lowerBound), encoding: .utf8) else { return nil }
        var req = HookRequest()
        let lines = text.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        if first.count >= 2 { req.method = String(first[0]); req.path = String(first[1]) }
        for l in lines.dropFirst() {
            if let i = l.firstIndex(of: ":") {
                let k = l[l.startIndex..<i].lowercased()
                let v = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
                req.headers[k] = v
            }
        }
        let len = Int(req.headers["content-length"] ?? "0") ?? 0
        let body = buf.subdata(in: r.upperBound..<buf.endIndex)
        guard body.count >= len else { return nil }
        req.body = body
        return req
    }

    /// 回答并关闭。空内容表示“不做任何决定”。
    func respond(_ body: Data = Data(), contentType: String = "application/json") {
        guard !finished else { return }
        var resp = Data("HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        resp.append(body)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        resp.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            var off = 0
            while off < p.count {
                let n = write(fd, p.baseAddress! + off, p.count - off)
                if n <= 0 { break }
                off += n
            }
        }
        finish()
    }

    func respond(text: String) { respond(Data(text.utf8), contentType: "text/plain; charset=utf-8") }

    private func finish() {
        guard !finished else { return }
        finished = true
        source?.cancel()
        source = nil
        close(fd)
        onFinish?(self)
    }
}

final class HookServer {
    let path: String
    var onRequest: ((HookRequest, HookConnection) -> Void)?
    private(set) var errorText: String?
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private var connections: [ObjectIdentifier: HookConnection] = [:]

    static var defaultPath: String {
        if let e = ProcessInfo.processInfo.environment["CATPETS_SOCK"], !e.isEmpty { return e }
        return supportDir.appendingPathComponent("catpets.sock").path
    }

    static var supportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CatPets", isDirectory: true)
    }

    init(path: String) { self.path = path }

    /// 这个通道现在有没有人在听（只连一下就断开，不改动任何文件）
    static func isServed(_ path: String) -> Bool {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in
            for (i, b) in bytes.enumerated() { p[i] = b }
            p[bytes.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        } == 0
    }

    func start() {
        signal(SIGPIPE, SIG_IGN)     // 对端先走了再写不能把应用带崩
        if let e = listen() { errorText = e; NSLog("CatPets: 本地通道没建成，收不到会话的消息：%@", e) }
    }

    func stop() {
        source?.cancel()
        source = nil
        if listenFD >= 0 {
            close(listenFD)
            listenFD = -1
            unlink(path)
        }
    }

    private func listen() -> String? {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard stat(dir, &st) == 0, st.st_uid == getuid() else { return "通道目录不是当前账号的：\(dir)" }
        chmod(dir, 0o700)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < cap else { return "通道路径太长" }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in
            for (i, b) in bytes.enumerated() { p[i] = b }
            p[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)

        // 残留的旧套接字：确认没有活的监听者才删；不是套接字的东西不碰
        var ls = stat()
        if lstat(path, &ls) == 0 {
            guard (ls.st_mode & S_IFMT) == S_IFSOCK, ls.st_uid == getuid() else { return "通道路径被别的文件占着：\(path)" }
            let probe = socket(AF_UNIX, SOCK_STREAM, 0)
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(probe, $0, len) }
            }
            let err = errno
            close(probe)
            if rc == 0 { return "已经有一个\(appDisplayName)在运行" }
            guard err == ECONNREFUSED || err == ENOENT else { return "旧通道状态不明（errno \(err)），没有动它" }
            unlink(path)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return "socket 失败 \(errno)" }
        let old = umask(0o177)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
        }
        umask(old)
        guard rc == 0 else { close(fd); return "bind 失败 \(errno)" }
        chmod(path, 0o600)
        guard Darwin.listen(fd, 64) == 0 else { close(fd); unlink(path); return "listen 失败 \(errno)" }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listenFD = fd
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        s.setEventHandler { [weak self] in self?.acceptAll() }
        s.resume()
        source = s
        return nil
    }

    private func acceptAll() {
        while true {
            let c = accept(listenFD, nil, nil)
            if c < 0 { return }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(c, F_SETFL, fcntl(c, F_GETFL) | O_NONBLOCK)
            // 对端必须是同一个账号（套接字权限已经保证，这里再核一次）
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else { close(c); continue }
            var pid: pid_t = 0
            var plen = socklen_t(MemoryLayout<pid_t>.size)
            getsockopt(c, 0 /* SOL_LOCAL */, 2 /* LOCAL_PEERPID */, &pid, &plen)
            let conn = HookConnection(fd: c, peerPid: pid)
            conn.onRequest = { [weak self] req, conn in self?.onRequest?(req, conn) }
            conn.onFinish = { [weak self] conn in self?.connections[ObjectIdentifier(conn)] = nil }
            connections[ObjectIdentifier(conn)] = conn
            conn.start()
        }
    }
}

// MARK: 进程关系（用来找出连接方上面的 Claude Code 进程）

func parentPid(of pid: pid_t) -> pid_t {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
    return info.kp_eproc.e_ppid
}

func processPath(of pid: pid_t) -> String {
    var buf = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return "" }
    return String(cString: buf)
}

/// 从连接方（curl）往上找第一个路径里带 claude 的进程
func claudeAncestor(of pid: pid_t) -> pid_t {
    var p = parentPid(of: pid)
    for _ in 0..<8 {
        guard p > 1 else { return 0 }
        if processPath(of: p).lowercased().contains("claude") { return p }
        p = parentPid(of: p)
    }
    return 0
}
