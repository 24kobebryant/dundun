// 猫咪桌宠的 Claude Code 钩子（编译版，和 catpets-claude-hook.sh 行为一样，省掉起 sh 和 curl 的时间）。
// 用法：catpets-claude-hook event|pretool|permission|stop
// 钩子输入（stdin 的 JSON）原样交给本机的桌宠应用（Unix 域套接字，不走网络）。
// 原则：应用没开、卡住、超时、出任何错，都不输出任何东西并以 0 退出，
// Claude Code 的行为和没装这个钩子时完全一样。只有应用明确回了内容才输出。
// 不带参数（老版本 Claude Code 不认 args 时会这样启动）：什么也不做，以 0 退出。
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

static double now(void) { struct timeval t; gettimeofday(&t, NULL); return t.tv_sec + t.tv_usec / 1e6; }

static int wait_fd(int fd, short ev, double deadline) {
    for (;;) {
        double left = deadline - now();
        if (left <= 0) return 0;
        struct pollfd p = {fd, ev, 0};
        int r = poll(&p, 1, (int)(left * 1000) + 1);
        if (r > 0) return 1;
        if (r < 0 && errno != EINTR) return 0;
    }
}

// 父进程（Claude Code）是不是非交互的 claude -p / --print：看它的命令行里有没有单独的 -p 或 --print。
// 看不到父进程的命令行、或者没有这两个参数，一律当成交互式。
static int noninteractive(void) {
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, getppid()};
    static char buf[65536];
    size_t len = sizeof buf;
    if (sysctl(mib, 3, buf, &len, NULL, 0) != 0 || len < sizeof(int)) return 0;
    int argc;
    memcpy(&argc, buf, sizeof argc);
    char *p = buf + sizeof argc, *end = buf + len;
    while (p < end && *p) p++;          // 可执行文件路径
    while (p < end && !*p) p++;
    for (int i = 0; i < argc && p < end; i++) {
        size_t l = strnlen(p, (size_t)(end - p));
        if (i > 0 && ((l == 2 && !memcmp(p, "-p", 2)) || (l == 7 && !memcmp(p, "--print", 7)))) return 1;
        p += l + 1;
    }
    return 0;
}

// 把 stdin 发给应用，回应的正文放进 *out（调用方不用释放，进程马上就退出）。成功返回 1；连不上、超时、出错返回 0。
static int post(const char *sock, const char *path, double max, const char *extra, char **out, size_t *outlen) {
    double deadline = now() + max;
    // 读 stdin
    size_t cap = 65536, n = 0;
    char *body = malloc(cap);
    if (!body) return 0;
    for (;;) {
        if (!wait_fd(0, POLLIN, deadline)) return 0;
        if (n == cap) { cap *= 2; body = realloc(body, cap); if (!body) return 0; }
        ssize_t r = read(0, body + n, cap - n);
        if (r < 0) { if (errno == EINTR || errno == EAGAIN) continue; return 0; }
        if (r == 0) break;
        n += (size_t)r;
    }
    // 连接（0.3 秒连不上就算了）
    struct sockaddr_un a;
    memset(&a, 0, sizeof a);
    a.sun_family = AF_UNIX;
    if (strlen(sock) >= sizeof a.sun_path) return 0;
    strcpy(a.sun_path, sock);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return 0;
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK);
    if (connect(fd, (struct sockaddr *)&a, sizeof a) != 0) {
        if (errno != EINPROGRESS) return 0;
        double cd = now() + 0.3;
        if (!wait_fd(fd, POLLOUT, cd < deadline ? cd : deadline)) return 0;
        int err = 0; socklen_t el = sizeof err;
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &el) != 0 || err != 0) return 0;
    }
    // 发
    const char *tb = getenv("__CFBundleIdentifier"), *tp = getenv("TERM_PROGRAM");
    char head[2048];
    int hl = snprintf(head, sizeof head,
                      "POST %s HTTP/1.1\r\nHost: catpets\r\nContent-Type: application/json\r\nX-Term-Bundle: %.200s\r\nX-Term-Program: %.200s\r\n%sContent-Length: %zu\r\nConnection: close\r\n\r\n",
                      path, tb ? tb : "", tp ? tp : "", extra ? extra : "", n);
    if (hl <= 0 || (size_t)hl >= sizeof head) return 0;
    const char *parts[2] = {head, body};
    size_t lens[2] = {(size_t)hl, n};
    for (int k = 0; k < 2; k++) {
        size_t off = 0;
        while (off < lens[k]) {
            ssize_t w = write(fd, parts[k] + off, lens[k] - off);
            if (w > 0) { off += (size_t)w; continue; }
            if (w < 0 && (errno == EAGAIN || errno == EINTR)) { if (!wait_fd(fd, POLLOUT, deadline)) return 0; continue; }
            return 0;
        }
    }
    // 收到对方关连接为止（应用回的是 Connection: close）
    size_t rc = 65536, rn = 0;
    char *resp = malloc(rc);
    if (!resp) return 0;
    for (;;) {
        if (!wait_fd(fd, POLLIN, deadline)) return 0;
        if (rn + 1 >= rc) { rc *= 2; resp = realloc(resp, rc); if (!resp) return 0; }
        ssize_t r = read(fd, resp + rn, rc - rn - 1);
        if (r < 0) { if (errno == EINTR || errno == EAGAIN) continue; return 0; }
        if (r == 0) break;
        rn += (size_t)r;
    }
    resp[rn] = 0;
    char *sep = strstr(resp, "\r\n\r\n");
    if (!sep) return 0;
    *out = sep + 4;
    *outlen = rn - (size_t)(sep + 4 - resp);
    return 1;
}

static int starts(const char *s, size_t n, const char *prefix) {
    size_t l = strlen(prefix);
    return n >= l && !memcmp(s, prefix, l);
}

static double env_secs(const char *name, double def) {
    const char *v = getenv(name);
    if (!v || !*v) return def;
    double d = atof(v);
    return d > 0 ? d : def;
}

int main(int argc, char **argv) {
    if (argc < 2) return 0;
    signal(SIGPIPE, SIG_IGN);
    const char *mode = argv[1];
    char sock[1024];
    const char *e = getenv("CATPETS_SOCK"), *home = getenv("HOME");
    if (e && *e) snprintf(sock, sizeof sock, "%s", e);
    else if (home) snprintf(sock, sizeof sock, "%s/Library/Application Support/CatPets/catpets.sock", home);
    else return 0;
    struct stat st;
    if (stat(sock, &st) != 0 || !S_ISSOCK(st.st_mode)) return 0;
    char *out = NULL;
    size_t n = 0;

    if (!strcmp(mode, "pretool")) {
        // 每次用工具前都会跑，必须快：平时只看“有人点了停止”的标记文件在不在，不在就立刻退出。
        char flag[1100];
        const char *slash = strrchr(sock, '/');
        if (!slash) return 0;
        snprintf(flag, sizeof flag, "%.*s/stop-pending", (int)(slash - sock), sock);
        if (access(flag, F_OK) != 0) return 0;
        if (!post(sock, "/pretool", 1, NULL, &out, &n)) return 0;
        if (starts(out, n, "{\"continue\":false")) { fwrite(out, 1, n, stdout); fputc('\n', stdout); }
        return 0;
    }
    if (!strcmp(mode, "permission")) {
        // 非交互会话没有人等着点气泡：只报一下状态，不等、不输出。
        if (noninteractive()) { post(sock, "/event", 1, "X-Noninteractive: 1\r\n", &out, &n); return 0; }
        // 等用户在气泡里点批准或拒绝；终端里的确认框同时可用，谁先答算谁的。
        if (!post(sock, "/permission", env_secs("CATPETS_PERMISSION_WAIT", 620), NULL, &out, &n)) return 0;
        if (starts(out, n, "{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":")) { fwrite(out, 1, n, stdout); fputc('\n', stdout); }
        return 0;
    }
    if (!strcmp(mode, "stop")) {
        // 只有老配置还会用到这一种；非交互会话不等。
        if (noninteractive()) return 0;
        if (!post(sock, "/stopwait", env_secs("CATPETS_REPLY_WAIT", 3500), NULL, &out, &n)) return 0;
        while (n > 0 && (out[n - 1] == '\n' || out[n - 1] == '\r')) n--;
        if (n == 0) return 0;
        fwrite(out, 1, n, stderr);
        fputc('\n', stderr);
        return 2;
    }
    post(sock, "/event", 2, NULL, &out, &n);
    return 0;
}
