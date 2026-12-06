import Cocoa

// ============================================================
//  XiaoQiang Passcode Tool v2.0.0 — macOS 原生版（Swift + AppKit）
//  与 Windows 版（C# WinForms）功能逐步骤一致：
//   · 扫描局域网 8086 极客页 → 确认官方中枢设备（只读，不触发取码）
//   · SSH 密码登录（SSH_ASKPASS，密码不落盘、不进命令行）
//   · 检查 fcgi-cgi / spawn-fcgi / nginx / 中枢容器
//   · 上传取码页三件套 → 安装 nginx 配置（校验失败自动回滚）
//   · 可选重启自愈 → curl 取码验证
//  仅依赖系统自带 OpenSSH 客户端（/usr/bin/ssh、/usr/bin/scp）。
//  版式：紧凑固定窗口 520×560、深色面板、标题行右侧版本号、
//  日志区深色等宽（绿=通过 红=失败 橙=提示 灰=说明）。
// ============================================================

let kAppVersion = "2.0.0"

// 配色学习 SSH tool：页面控件跟随系统外观，仅日志区为深色
let C_BG = NSColor(calibratedRed: 0.047, green: 0.055, blue: 0.070, alpha: 1)
let C_LOG = NSColor(white: 0.80, alpha: 1)

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// ============================================================ 内嵌素材
// nginx 站点配置（与 r804 真机一致）
let kConf = """
server {
    listen 8087;
    listen [::]:8087;
    server_name _;
    root /data/other/cg8087/www;
    index index.html;
    location /cgi-bin/ {
        fastcgi_pass 127.0.0.1:8920;
        fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;
        fastcgi_param QUERY_STRING $query_string;
        fastcgi_param REQUEST_METHOD $request_method;
        fastcgi_param CONTENT_TYPE $content_type;
        fastcgi_param CONTENT_LENGTH $content_length;
        fastcgi_param GATEWAY_INTERFACE CGI/1.1;
        fastcgi_param SERVER_PROTOCOL $server_protocol;
        fastcgi_param REMOTE_ADDR $remote_addr;
        fastcgi_param SERVER_ADDR $server_addr;
        fastcgi_param SERVER_PORT $server_port;
        fastcgi_read_timeout 30s;
    }
}

"""

// 重启自愈脚本（conf 丢失时从 /data 补回并 reload，校验失败自动撤销）
let kRestore = """
#!/bin/sh
# 取码页自愈：conf 丢失时从 /data 补回并 reload（校验失败自动撤销）
REL=/etc/nginx/conf.d/97-cg8087.conf
SRC=/data/other/cg8087/97-cg8087.conf
if [ ! -f "$REL" ] && [ -f "$SRC" ]; then
  cp "$SRC" "$REL"
  if nginx -t >/dev/null 2>&1; then
    nginx -s reload >/dev/null 2>&1
  else
    rm -f "$REL"
  fi
fi
exit 0

"""

// 取码页 HTML：随 .app 打包（与线上部署版逐字节一致）
func pageHTML() -> String {
    if let u = Bundle.main.url(forResource: "page", withExtension: "html"),
       let s = try? String(contentsOf: u, encoding: .utf8) { return s }
    return ""
}

// 自动探测容器版取码脚本（不写死 PID，运行时拼接保证 sed 表达式逐字符一致）
func codeScript() -> String {
    let q = "\"", b = "\\"
    let sedP = "s/.*" + b + q + "passcode" + b + q + ":" + b + q + b + "([0-9]*" + b + ")" + b + q + ".*/" + b + "1/p"
    let sedU = "s/.*" + b + q + "url" + b + q + ":" + b + q + b + "([^" + b + q + "]*" + b + ")" + b + q + ".*/" + b + "1/p"
    var s = [String]()
    s.append("#!/bin/sh")
    s.append("echo " + q + "Content-Type: application/json" + q)
    s.append("echo " + q + "Cache-Control: no-store" + q)
    s.append("echo " + q + q)
    s.append("PID=$(ps w | grep " + q + "busybox init" + q + " | grep -v grep | awk '{print $1}' | head -1)")
    s.append("if [ -z " + q + "$PID" + q + " ]; then")
    s.append("  printf '{" + q + "error" + q + ":" + q + "central container not found" + q + "}" + b + "n'")
    s.append("  exit 0")
    s.append("fi")
    s.append("R=$(chroot /proc/$PID/root /usr/bin/mips_callapi --topic local/autoWebConfig/getCentralLinkInfo --timeout 8000 2>/dev/null)")
    s.append("P=$(echo " + q + "$R" + q + " | sed -n " + q + sedP + q + ")")
    s.append("U=$(echo " + q + "$R" + q + " | sed -n " + q + sedU + q + ")")
    s.append("if [ -n " + q + "$P" + q + " ]; then")
    s.append("  printf " + q + "{" + b + q + "passcode" + b + q + ":" + b + q + "%s" + b + q + "," + b + q + "url" + b + q + ":" + b + q + "%s" + b + q + "}" + b + "n" + q + " " + q + "$P" + q + " " + q + "$U" + q)
    s.append("else")
    s.append("  printf " + q + "{" + b + q + "error" + b + q + ":" + b + q + "central not ready" + b + q + "}" + b + "n" + q)
    s.append("fi")
    return s.joined(separator: "\n") + "\n"
}

// ============================================================ 工具函数
func runShell(_ launch: String, _ args: [String], env: [String: String]? = nil, timeout: TimeInterval = 45)
    -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: launch)
    p.arguments = args
    if let e = env {
        var m = ProcessInfo.processInfo.environment
        for (k, v) in e { m[k] = v }
        p.environment = m
    }
    let pipe = Pipe()
    p.standardOutput = pipe; p.standardError = pipe
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, "\(error)") }
    let done = DispatchSemaphore(value: 0)
    var out = ""
    DispatchQueue.global().async {
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        out = String(data: d, encoding: .utf8) ?? ""
        done.signal()
    }
    if done.wait(timeout: .now() + timeout) == .timedOut {
        p.terminate(); return (-2, "timeout")
    }
    p.waitUntilExit()
    return (p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines))
}

func which(_ name: String) -> String? {
    for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
        let f = "\(dir)/\(name)"
        if FileManager.default.isExecutableFile(atPath: f) { return f }
    }
    for f in ["/usr/bin/\(name)", "/bin/\(name)"] {
        if FileManager.default.isExecutableFile(atPath: f) { return f }
    }
    return nil
}

func re1(_ s: String, _ pattern: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
    let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    guard let g = m?.range(at: 1), let r = Range(g, in: s) else { return nil }
    return String(s[r])
}

func gatewayIP() -> String? {
    guard let r = which("route") else { return nil }
    let (_, out) = runShell(r, ["-n", "get", "default"], timeout: 6)
    return re1(out, "gateway:\\s*([0-9.]+)")
}

/// TCP 探测（非阻塞 connect + poll），不 spawn 进程，适合整网段并发
func portOpen(_ ip: String, _ port: Int, timeoutMs: Int = 2000) -> Bool {
    var hints = addrinfo()
    hints.ai_family = AF_INET
    hints.ai_socktype = SOCK_STREAM
    hints.ai_protocol = IPPROTO_TCP
    var res: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(ip, String(port), &hints, &res) == 0, let ai = res else { return false }
    defer { freeaddrinfo(res) }
    let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
    if fd < 0 { return false }
    defer { close(fd) }
    let flags = fcntl(fd, F_GETFL, 0)
    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    if connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 { return true }
    if errno != EINPROGRESS { return false }
    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
    if poll(&pfd, 1, Int32(timeoutMs)) <= 0 { return false }
    var err: Int32 = 0, len = socklen_t(MemoryLayout<Int32>.size)
    if getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) != 0 { return false }
    return err == 0
}

/// 只读抓取（响应头 + 首页前若干字节）：确认是否极客页，不调用取码接口
func httpHead(_ urlStr: String, timeout: TimeInterval = 4, maxBytes: Int = 4096) -> String {
    guard let u = URL(string: urlStr) else { return "" }
    var req = URLRequest(url: u, timeoutInterval: timeout)
    req.httpMethod = "GET"
    req.cachePolicy = .reloadIgnoringLocalCacheData
    var text = ""
    let sem = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: req) { data, resp, _ in
        defer { sem.signal() }
        var s = ""
        if let h = resp as? HTTPURLResponse {
            s += "HTTP/\(h.statusCode)\n"
            for (k, v) in h.allHeaderFields { s += "\(k): \(v)\n" }
        }
        if let d = data { s += String(data: d.prefix(maxBytes), encoding: .utf8) ?? "" }
        text = s
    }.resume()
    if sem.wait(timeout: .now() + timeout + 1) == .timedOut { return "" }
    return text
}

/// 路由器是 Linux：统一 LF、UTF-8 无 BOM，权限 0600（远端再 chmod 755）
func writeTemp(_ name: String, _ content: String) -> String {
    let p = NSTemporaryDirectory() + "gpf_" + name
    let data = Data(content.replacingOccurrences(of: "\r\n", with: "\n").utf8)
    try? data.write(to: URL(fileURLWithPath: p), options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p)
    return p
}

// ============================================================ SSH / SCP
var askSeq = 0
let askLock = NSLock()

func makeAskPass(_ pwd: String) -> (String, [String: String]) {
    askLock.lock(); askSeq += 1; let n = askSeq; askLock.unlock()
    let tmp = NSTemporaryDirectory() + "xqpt_askpass_\(n).sh"
    try? "#!/bin/sh\nprintf \"%s\\n\" \"$GPF_PW\"\n".write(toFile: tmp, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tmp)
    return (tmp, ["GPF_PW": pwd, "SSH_ASKPASS": tmp, "SSH_ASKPASS_REQUIRE": "force", "DISPLAY": ":0"])
}

func sshOpts(_ port: Int, scp: Bool) -> [String] {
    var a = ["-o", "HostKeyAlgorithms=+ssh-rsa", "-o", "PubkeyAcceptedAlgorithms=+ssh-rsa",
             "-o", "PubkeyAuthentication=no", "-o", "PreferredAuthentications=password",
             "-o", "NumberOfPasswordPrompts=1", "-o", "StrictHostKeyChecking=no",
             "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=8"]
    if scp { a += ["-O", "-P", String(port)] } else { a += ["-p", String(port)] }
    return a
}

/// 纯密码认证（走 SSH_ASKPASS，不依赖 pty/expect）；命令作为单个 argv 传入，无需本地转义
func sshPass(_ ip: String, _ port: Int, _ pwd: String, _ cmd: String, timeout: TimeInterval = 45)
    -> (Int32, String) {
    guard let ssh = which("ssh") else { return (-1, "找不到 ssh 客户端（macOS 应自带 /usr/bin/ssh）") }
    let (ask, env) = makeAskPass(pwd)
    defer { try? FileManager.default.removeItem(atPath: ask) }
    return runShell(ssh, sshOpts(port, scp: false) + ["root@\(ip)", cmd], env: env, timeout: timeout)
}

/// 路由器多为 dropbear（无 sftp-server），-O 走传统 SCP 协议；老版本无 -O 时去掉重试
func scpPass(_ ip: String, _ port: Int, _ pwd: String, _ local: String, _ remote: String,
             timeout: TimeInterval = 60) -> (Int32, String) {
    guard let scp = which("scp") else { return (-1, "找不到 scp 客户端（macOS 应自带 /usr/bin/scp）") }
    let (ask, env) = makeAskPass(pwd)
    defer { try? FileManager.default.removeItem(atPath: ask) }
    let target = "root@\(ip):\(remote)"
    var r = runShell(scp, sshOpts(port, scp: true) + [local, target], env: env, timeout: timeout)
    if r.0 != 0 && r.1.lowercased().contains("unknown option") {
        // 老版 OpenSSH（<9.0）无 -O，且默认即传统协议，去掉 -O 重试
        let opts = sshOpts(port, scp: true).filter { $0 != "-O" }
        r = runShell(scp, opts + [local, target], env: env, timeout: timeout)
    }
    return r
}

func ipNumericLess(_ a: String, _ b: String) -> Bool {
    return a.compare(b, options: .numeric) == .orderedAscending
}

// ============================================================ 主界面
final class AppDelegate: NSObject, NSApplicationDelegate {
    var win: NSWindow!
    var ipField: NSTextField!
    var portField: NSTextField!
    var pwdField: NSTextField!
    var healCheck: NSButton!
    var logView: NSTextView!
    var statusLbl: NSTextField!
    var runBtn: NSButton!
    var devStack: NSStackView!
    var devBox: NSBox!
    var devRowViews: [NSView] = []
    var devRowIndex: [ObjectIdentifier: Int] = [:]
    var devSelectedRow = -1
    var btnHandlers: [() -> Void] = []
    var devs: [(ip: String, note: String)] = []
    var busy = false
    let work = DispatchQueue(label: "xqpt.work", qos: .userInitiated)

    enum LK { case plain, ok, err, warn, dim, hl }

    func applicationDidFinishLaunching(_ n: Notification) {
        buildUI(); centerAndTop()
        if let gw = gatewayIP() { ipField.stringValue = gw }
        log("就绪 v\(kAppVersion)。仅适用自带官方中枢并已启用的路由器（如 BE3600 家庭套装版 / RN04）。", .dim)
        log("扫描只读探测 8086 极客页，不会触发取码；也可手填 IP/域名。SSH 需已开启。", .dim)
        if which("ssh") != nil && which("scp") != nil {
            log("本机 OpenSSH 客户端就绪", .ok)
        } else {
            log("未找到 ssh / scp：请确认系统 OpenSSH 客户端可用（/usr/bin/ssh）", .warn)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    // ---------- 控件工厂
    func lbl(_ s: String, _ size: CGFloat = 12, _ bold: Bool = false, _ color: NSColor? = nil) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        if let c = color { l.textColor = c }
        return l
    }
    func mkField(_ placeholder: String, _ width: CGFloat, mono: Bool = false, secret: Bool = false) -> NSTextField {
        let f: NSTextField = secret ? NSSecureTextField() : NSTextField()
        f.placeholderString = placeholder
        f.font = mono ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                      : NSFont.systemFont(ofSize: 12)
        if width > 0 { f.widthAnchor.constraint(equalToConstant: width).isActive = true }
        return f
    }
    func mkBtn(_ t: String, accent: Bool = false, small: Bool = false, _ act: @escaping () -> Void) -> NSButton {
        let b = NSButton(title: t, target: nil, action: nil)
        b.bezelStyle = small ? .inline : .rounded
        if small { b.controlSize = .small; b.font = NSFont.systemFont(ofSize: 10.5) }
        b.target = self; b.action = #selector(fireBtn(_:))
        b.tag = btnHandlers.count
        btnHandlers.append(act)
        if accent { b.keyEquivalent = "\r" }
        return b
    }
    @objc func fireBtn(_ s: NSButton) { btnHandlers[s.tag]() }

    // ---------- 布局（版式学习 SSH tool：系统配色、圆角设备框、小日志区）
    func buildUI() {
        let W: CGFloat = 500
        win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: 417),
                       styleMask: [.titled, .closable, .miniaturizable],
                       backing: .buffered, defer: false)
        win.title = "XiaoQiang Passcode Tool"
        let cv = win.contentView!

        // 标题行：标题左、版本号右
        let titleRow = NSStackView()
        titleRow.orientation = .horizontal; titleRow.spacing = 6; titleRow.distribution = .fill
        let title = lbl("中枢取码页 · 一键刷入", 13, true)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let ver = lbl("v\(kAppVersion)", 10.5, false, .secondaryLabelColor)
        titleRow.addArrangedSubview(title)
        titleRow.addArrangedSubview(spacer)
        titleRow.addArrangedSubview(ver)

        statusLbl = lbl("未扫描", 11); statusLbl.textColor = .secondaryLabelColor
        let scanB = mkBtn("扫描局域网") { [weak self] in self?.doScan() }
        let topRow = NSStackView(views: [scanB, statusLbl])
        topRow.orientation = .horizontal; topRow.spacing = 10

        // 设备列表：圆角框（学习 SSH tool 的 NSBox），行可点选高亮
        devBox = NSBox()
        devBox.titlePosition = .noTitle
        devBox.cornerRadius = 8
        devBox.boxType = .primary
        devStack = NSStackView()
        devStack.orientation = .vertical; devStack.alignment = .leading; devStack.spacing = 2
        devStack.translatesAutoresizingMaskIntoConstraints = false
        if let dc = devBox.contentView {
            dc.addSubview(devStack)
            NSLayoutConstraint.activate([
                devStack.leadingAnchor.constraint(equalTo: dc.leadingAnchor, constant: 8),
                devStack.trailingAnchor.constraint(equalTo: dc.trailingAnchor, constant: -8),
                devStack.topAnchor.constraint(equalTo: dc.topAnchor, constant: 5),
                devStack.bottomAnchor.constraint(lessThanOrEqualTo: dc.bottomAnchor, constant: -5),
            ])
        }
        devBox.widthAnchor.constraint(equalToConstant: W - 32).isActive = true
        devBox.heightAnchor.constraint(equalToConstant: 76).isActive = true

        ipField = mkField("扫描后自动选中，也可手填 IP 或域名", 0, mono: true)
        portField = mkField("22", 60, mono: true)
        portField.stringValue = "22"
        pwdField = mkField("SSH 登录密码，本工具不改动路由器密码", 0, secret: true)

        healCheck = NSButton(checkboxWithTitle: "重启自愈（推荐）", target: nil, action: nil)
        healCheck.state = .on
        healCheck.font = NSFont.systemFont(ofSize: 11)
        // 端口输入框 + 重启自愈勾选框同一行（间隔 32pt 防误触）
        let portTail = NSView()
        portTail.setContentHuggingPriority(.init(1), for: .horizontal)
        let portCell = NSStackView(views: [portField, healCheck, portTail])
        portCell.orientation = .horizontal; portCell.distribution = .fill; portCell.spacing = 32

        runBtn = mkBtn("一键刷入", accent: true) { [weak self] in self?.doFlash() }
        let bVerify = mkBtn("仅验证取码") { [weak self] in self?.doVerify() }
        let bOpen = mkBtn("打开取码页") { [weak self] in self?.openPage() }
        let bUninst = mkBtn("卸载") { [weak self] in self?.doUninstall() }
        let btnRow = NSStackView(views: [runBtn, bVerify, bOpen, bUninst])
        btnRow.orientation = .horizontal; btnRow.spacing = 8

        logView = NSTextView()
        logView.isEditable = false
        logView.backgroundColor = C_BG
        logView.textColor = C_LOG
        logView.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        logView.textContainerInset = NSSize(width: 6, height: 6)
        let lsv = NSScrollView()
        lsv.documentView = logView; lsv.hasVerticalScroller = true; lsv.borderType = .lineBorder
        lsv.translatesAutoresizingMaskIntoConstraints = false

        // 目标 IP / root 密码 / SSH 端口：同一网格 → 三个标签右缘同线（"P""码""口"对齐），
        // 三个输入框左缘完全对齐；IP、root 密码框拉满整行
        let ipLabel = lbl("目标 IP", 11); ipLabel.alignment = .right
        let pwdLabel = lbl("root 密码", 11); pwdLabel.alignment = .right
        let portLabel = lbl("SSH 端口", 11); portLabel.alignment = .right
        for l in [ipLabel, pwdLabel, portLabel] {
            l.widthAnchor.constraint(equalToConstant: 78).isActive = true
        }
        let fields = NSGridView(views: [
            [ipLabel, ipField],
            [pwdLabel, pwdField],
            [portLabel, portCell],
        ])
        fields.rowSpacing = 6; fields.columnSpacing = 8
        fields.column(at: 0).xPlacement = .trailing
        fields.column(at: 1).xPlacement = .fill
        fields.widthAnchor.constraint(equalToConstant: W - 32).isActive = true

        let col = NSStackView(views: [titleRow, topRow, devBox, fields, btnRow, lsv])
        col.orientation = .vertical; col.alignment = .leading; col.spacing = 8
        col.translatesAutoresizingMaskIntoConstraints = false
        cv.addSubview(col)
        NSLayoutConstraint.activate([
            col.topAnchor.constraint(equalTo: cv.topAnchor, constant: 14),
            col.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 16),
            col.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -16),
            titleRow.widthAnchor.constraint(equalTo: col.widthAnchor),
            lsv.widthAnchor.constraint(equalTo: col.widthAnchor),
            lsv.heightAnchor.constraint(equalToConstant: 128),
        ])
    }

    func centerAndTop() {
        guard let screen = NSScreen.main else { win.center(); win.makeKeyAndOrderFront(nil); return }
        let f = win.frame
        win.setFrameOrigin(NSPoint(x: screen.frame.midX - f.width / 2, y: screen.frame.midY - f.height / 2))
        win.level = .floating
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.win.level = .normal }
    }

    func renderRows() {
        devStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        devRowViews.removeAll()
        devRowIndex.removeAll()
        devSelectedRow = -1
        for (i, d) in devs.enumerated() {
            let l = NSTextField(labelWithString: "\(d.ip)   \(d.note)")
            l.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
            l.lineBreakMode = .byTruncatingTail
            let b = mkBtn("选择", small: true) { [weak self] in self?.selectRow(i) }
            let row = NSStackView(views: [l, b])
            row.orientation = .horizontal; row.spacing = 10
            let cell = NSView()
            cell.wantsLayer = true
            cell.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                row.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
                row.topAnchor.constraint(equalTo: cell.topAnchor, constant: 1),
                row.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -1),
                cell.widthAnchor.constraint(equalToConstant: 448),
                cell.heightAnchor.constraint(equalToConstant: 20),
            ])
            // 点击整行 → 选中并高亮（按钮自身的点击不会被行手势吞掉）
            let tap = NSClickGestureRecognizer(target: self, action: #selector(rowTapped(_:)))
            tap.buttonMask = 1
            cell.addGestureRecognizer(tap)
            devStack.addArrangedSubview(cell)
            devRowViews.append(cell)
            devRowIndex[ObjectIdentifier(cell)] = i
        }
        applyRowHighlight()
    }

    @objc func rowTapped(_ g: NSClickGestureRecognizer) {
        guard let cell = g.view, let i = devRowIndex[ObjectIdentifier(cell)] else { return }
        selectRow(i)
    }

    func selectRow(_ i: Int) {
        guard i >= 0 && i < devs.count else { return }
        devSelectedRow = i
        ipField.stringValue = devs[i].ip
        applyRowHighlight()
    }

    func applyRowHighlight() {
        for (i, v) in devRowViews.enumerated() {
            let on = (i == devSelectedRow)
            v.layer?.backgroundColor = on
                ? NSColor.selectedContentBackgroundColor.cgColor : NSColor.clear.cgColor
            v.layer?.cornerRadius = 4
            if let sv = v.subviews.first as? NSStackView {
                for case let tf as NSTextField in sv.arrangedSubviews {
                    tf.textColor = on ? .selectedMenuItemTextColor
                                      : (devs[i].note.contains("已部署") ? .systemGreen : .labelColor)
                }
            }
        }
    }

    // ---------- 日志 / 状态
    func log(_ s: String, _ kind: LK = .plain) {
        let colors: [LK: NSColor] = [.plain: C_LOG, .ok: .systemGreen, .err: .systemRed,
                                     .warn: .systemOrange, .dim: .secondaryLabelColor, .hl: .systemPurple]
        let body = { [weak self] in
            guard let self = self, let f = self.logView.font else { return }
            let ts = DateFormatter(); ts.dateFormat = "HH:mm:ss"
            let att: [NSAttributedString.Key: Any] = [.foregroundColor: colors[kind] ?? .labelColor, .font: f]
            self.logView.textStorage?.append(NSAttributedString(
                string: "\(ts.string(from: Date()))  \(s)\n", attributes: att))
            self.logView.scrollToEndOfDocument(nil)
        }
        if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
    }
    func setBusy(_ b: Bool) {
        DispatchQueue.main.async {
            self.busy = b
            self.runBtn.isEnabled = !b
            self.runBtn.title = b ? "执行中…请稍候" : "一键刷入"
        }
    }
    func alert(_ s: String) {
        DispatchQueue.main.async { let a = NSAlert(); a.messageText = s; a.runModal() }
    }
    func confirm(_ s: String) -> Bool {
        let a = NSAlert(); a.messageText = "确认卸载"; a.informativeText = s
        a.alertStyle = .warning
        a.addButton(withTitle: "继续"); a.addButton(withTitle: "取消")
        return a.runModal() == .alertFirstButtonReturn
    }

    /// 返回 nil 表示校验不通过（错误已写日志）
    func checkInputs() -> (ip: String, port: Int, pwd: String, heal: Bool)? {
        let ip = ipField.stringValue.trimmingCharacters(in: .whitespaces)
        if ip.isEmpty { log("请先扫描选择设备，或手动填写 IP / 域名。", .err); return nil }
        guard let port = Int(portField.stringValue.trimmingCharacters(in: .whitespaces)),
              port >= 1, port <= 65535 else { log("SSH 端口无效。", .err); return nil }
        let pwd = pwdField.stringValue
        if pwd.isEmpty { log("请填写 root 密码（本工具用密码登录，不改路由器密码）。", .err); return nil }
        if which("ssh") == nil || which("scp") == nil {
            log("缺少 OpenSSH 客户端：请确认 /usr/bin/ssh 与 /usr/bin/scp 可用。", .err); return nil
        }
        return (ip, port, pwd, healCheck.state == .on)
    }

    // ---------- 扫描（只读，安全）
    func doScan() {
        if busy { return }
        setBusy(true)
        DispatchQueue.main.async { self.statusLbl.stringValue = "扫描中…" }
        work.async {
            var targets: [String] = []
            let gw = gatewayIP()
            if let g = gw { targets.append(g) }
            targets.append("192.168.31.1")
            if let g = gw {
                let base = g.components(separatedBy: ".").dropLast().joined(separator: ".")
                for i in 1..<255 { targets.append("\(base).\(i)") }
            }
            targets = Array(Set(targets))
            let total = targets.count
            var found: [(ip: String, note: String)] = []
            let lock = NSLock()
            var done = 0
            DispatchQueue.concurrentPerform(iterations: total) { i in
                let ip = targets[i]
                lock.lock(); done += 1; let d = done; lock.unlock()
                if d % 40 == 0 || d == total {
                    DispatchQueue.main.async { self.statusLbl.stringValue = "扫描中 \(d)/\(total)" }
                }
                guard portOpen(ip, 8086, timeoutMs: 900) else { return }
                let head = httpHead("http://\(ip):8086/", timeout: 4)
                guard head.contains("米家自动化极客版")
                    || head.lowercased().contains("x-mijia-geek-version") else { return }
                let tag = "中枢极客版" + (portOpen(ip, 8087, timeoutMs: 700) ? " · 取码页已部署" : " · 取码页未部署")
                lock.lock(); found.append((ip, tag)); lock.unlock()
            }
            let list = found.sorted { ipNumericLess($0.ip, $1.ip) }
            self.devs = list
            DispatchQueue.main.async {
                self.statusLbl.stringValue = "发现 \(list.count) 台中枢设备"
                self.renderRows(); self.setBusy(false)
            }
            if list.isEmpty { self.log("未发现中枢设备，请手填 IP 或域名", .warn) }
            for d in list { self.log("\(d.ip)  \(d.note)", .ok) }
        }
    }

    // ---------- 一键刷入（六步）
    func doFlash() {
        if busy { return }
        guard let c = checkInputs() else { return }
        setBusy(true)
        log("===== \(c.ip) 开始刷入 =====", .hl)
        work.async { self.flash(c.ip, c.port, c.pwd, c.heal); self.setBusy(false) }
    }

    func flash(_ ip: String, _ port: Int, _ pwd: String, _ heal: Bool) {
        DispatchQueue.main.async { self.statusLbl.stringValue = "连接测试…" }
        log("① 测试 SSH 登录 \(ip):\(port) …")
        let probe = sshPass(ip, port, pwd, "echo GPF_OK; uname -m; cat /proc/xiaoqiang/model 2>/dev/null", timeout: 25)
        guard probe.1.contains("GPF_OK") else {
            log("SSH 登录失败：\(probe.1)", .err)
            log("请检查：IP/端口/密码是否正确；路由器 SSH 是否已开启。", .err)
            DispatchQueue.main.async { self.statusLbl.stringValue = "SSH 登录失败" }
            return
        }
        log("SSH 登录成功。" + probe.1.replacingOccurrences(of: "GPF_OK", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " / "), .ok)

        log("② 检查依赖与中枢容器…")
        let chk = sshPass(ip, port, pwd,
            "ls /usr/bin/fcgi-cgi /usr/bin/spawn-fcgi >/dev/null 2>&1 && echo DEP_OK; " +
            "netstat -ltn 2>/dev/null | grep -q ':8920 ' && echo FCGI_UP; " +
            "ps w | grep 'busybox init' | grep -v grep | head -1 | sed 's/^ *//' | cut -d' ' -f1 | sed 's/^/CENTRAL_PID=/'")
        guard chk.1.contains("DEP_OK") else {
            log("路由器缺少 fcgi-cgi/spawn-fcgi。本工具面向自带这些组件的官方固件；", .err)
            log("如确认机型支持，请按资料包《教程1》第 1 步手工补装二进制后重试。", .err)
            DispatchQueue.main.async { self.statusLbl.stringValue = "依赖缺失" }
            return
        }
        log("fcgi-cgi / spawn-fcgi 存在。", .ok)
        if !chk.1.contains("FCGI_UP") {
            log("fcgi-cgi 未运行，重启 nginx 服务拉起…")
            _ = sshPass(ip, port, pwd, "/etc/init.d/nginx restart >/dev/null 2>&1; sleep 2; netstat -ltn | grep -q ':8920 ' && echo FCGI_UP")
        }
        guard let pid = re1(chk.1, "CENTRAL_PID=([0-9]+)"), !pid.isEmpty else {
            log("未发现官方中枢容器（busybox init 进程）。请确认本机自带中枢且已在米家中启用。", .err)
            DispatchQueue.main.async { self.statusLbl.stringValue = "中枢容器未运行" }
            return
        }
        log("官方中枢容器运行中，PID=\(pid)（脚本采用自动探测，重启后无需修改）。", .ok)

        log("③ 生成并上传取码页文件…")
        let fConf = writeTemp("97-cg8087.conf", kConf)
        let fHtml = writeTemp("index.html", pageHTML())
        let fCode = writeTemp("code", codeScript())
        let fRest = writeTemp("31_passcode_restore.sh", kRestore)
        if pageHTML().isEmpty { log("取码页素材 page.html 缺失，无法继续。", .err); return }
        _ = sshPass(ip, port, pwd, "mkdir -p /data/other/cg8087/www/cgi-bin")
        let u1 = scpPass(ip, port, pwd, fConf, "/data/other/cg8087/97-cg8087.conf")
        let u2 = scpPass(ip, port, pwd, fHtml, "/data/other/cg8087/www/index.html")
        let u3 = scpPass(ip, port, pwd, fCode, "/data/other/cg8087/www/cgi-bin/code")
        if u1.0 != 0 || u2.0 != 0 || u3.0 != 0 {
            log("上传失败：\(u1.1) \(u2.1) \(u3.1)", .err)
            DispatchQueue.main.async { self.statusLbl.stringValue = "上传失败" }
            return
        }
        log("三个文件已上传到 /data/other/cg8087/。", .ok)

        log("④ 安装 nginx 配置并生效…")
        let inst = sshPass(ip, port, pwd,
            "chmod 755 /data/other/cg8087/www/cgi-bin/code; " +
            "cp /data/other/cg8087/97-cg8087.conf /etc/nginx/conf.d/97-cg8087.conf; " +
            "if nginx -t >/dev/null 2>&1; then nginx -s reload && echo NGINX_OK; " +
            "else rm -f /etc/nginx/conf.d/97-cg8087.conf; echo NGINX_CONF_BAD; fi")
        guard inst.1.contains("NGINX_OK") else {
            log("nginx 配置校验失败，已自动撤销，未影响路由器现有服务。输出：\(inst.1)", .err)
            DispatchQueue.main.async { self.statusLbl.stringValue = "nginx 校验失败" }
            return
        }
        log("nginx 已加载取码页配置（8087 端口）。", .ok)

        if heal {
            log("⑤ 配置重启自愈…")
            _ = scpPass(ip, port, pwd, fRest, "/data/other/cg8087/31_passcode_restore.sh")
            let h = sshPass(ip, port, pwd,
                "chmod 755 /data/other/cg8087/31_passcode_restore.sh; " +
                "if [ -d /data/auto_run ] && [ -f /data/auto_run/auto_run.sh ]; then " +
                "  cp /data/other/cg8087/31_passcode_restore.sh /data/auto_run/; echo HEAL_AUTORUN; " +
                "else " +
                "  grep -q 31_passcode_restore /etc/crontabs/root 2>/dev/null || " +
                "  echo '*/1 * * * * /bin/sh /data/other/cg8087/31_passcode_restore.sh >/dev/null 2>&1' >> /etc/crontabs/root; " +
                "  kill -HUP $(pidof crond) 2>/dev/null; echo HEAL_CRON; " +
                "fi")
            if h.1.contains("HEAL_AUTORUN") { log("自愈已挂入 /data/auto_run（随现有加载器每分钟执行）。", .ok) }
            else if h.1.contains("HEAL_CRON") { log("自愈已写入 crontab（每分钟检查补回）。", .ok) }
            else { log("自愈配置结果不确定：\(h.1)", .warn) }
        }

        log("⑥ 验证取码接口…")
        verify(ip, port, pwd)
        for f in [fConf, fHtml, fCode, fRest] { try? FileManager.default.removeItem(atPath: f) }
    }

    func verify(_ ip: String, _ port: Int, _ pwd: String) {
        let v = sshPass(ip, port, pwd, "curl -s --max-time 12 'http://127.0.0.1:8087/cgi-bin/code'", timeout: 30)
        if let code = re1(v.1, "\"passcode\":\"([0-9]+)\"") {
            log("取码成功！本次登录码：\(code)（旧码已作废，仅供验证）", .ok)
            log("浏览器打开 http://\(ip):8087/ 点按钮取新码 → http://\(ip):8086/ 登录。", .ok)
            DispatchQueue.main.async { self.statusLbl.stringValue = "部署完成 ✔  http://\(ip):8087/" }
            log("===== \(ip) 完成 =====", .ok)
        } else if v.1.contains("central") {
            log("页面已就绪，但中枢接口未返回登录码：\(v.1)", .err)
            log("多为中枢未完全启动，稍后在网页上重试；持续失败请在米家中确认中枢已启用。", .err)
            DispatchQueue.main.async { self.statusLbl.stringValue = "页面已装好，中枢待就绪" }
        } else {
            log("验证未通过：\(v.1)", .err)
            DispatchQueue.main.async { self.statusLbl.stringValue = "验证失败" }
        }
    }

    func doVerify() {
        if busy { return }
        guard let c = checkInputs() else { return }
        setBusy(true)
        work.async { self.log("验证取码接口…"); self.verify(c.ip, c.port, c.pwd); self.setBusy(false) }
    }

    func openPage() {
        let ip = ipField.stringValue.trimmingCharacters(in: .whitespaces)
        if ip.isEmpty { alert("请先填写目标 IP"); return }
        guard let u = URL(string: "http://\(ip):8087/") else { return }
        NSWorkspace.shared.open(u)
        log("已在浏览器打开 http://\(ip):8087/", .dim)
    }

    func doUninstall() {
        if busy { return }
        guard let c = checkInputs() else { return }
        guard confirm("将移除取码页 nginx 配置与自愈任务（/data 下文件保留，可随时重刷）。继续？") else { return }
        setBusy(true)
        work.async {
            self.log("卸载取码页…")
            let r = sshPass(c.ip, c.port, c.pwd,
                "rm -f /etc/nginx/conf.d/97-cg8087.conf /data/auto_run/31_passcode_restore.sh; " +
                "sed -i '/31_passcode_restore/d' /etc/crontabs/root 2>/dev/null; " +
                "kill -HUP $(pidof crond) 2>/dev/null; " +
                "nginx -t >/dev/null 2>&1 && nginx -s reload && echo UNINST_OK")
            if r.1.contains("UNINST_OK") {
                self.log("已卸载并 reload。/data/other/cg8087/ 文件保留，可随时重刷。", .ok)
                DispatchQueue.main.async { self.statusLbl.stringValue = "已卸载" }
            } else { self.log("卸载结果不确定：\(r.1)", .err) }
            self.setBusy(false)
        }
    }
}

// ============================================================ 入口
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)

// --selftest：校验内嵌素材（Bundle 内 page.html 可读到、脚本内容与预期一致），不启动 GUI
if CommandLine.arguments.contains("--selftest") {
    let html = pageHTML()
    print("page.html bytes=\(Data(html.utf8).count)")
    print("conf lines=\(kConf.split(separator: "\n").count) listen8087=\(kConf.contains("listen 8087;"))")
    print("restore has_reload=\(kRestore.contains("nginx -s reload"))")
    let cs = codeScript()
    let want = "s/.*\\\"passcode\\\":\\\"\\([0-9]*\\)\\\".*/\\1/p"
    print("code lines=\(cs.split(separator: "\n").count) sedpasscode=\(cs.range(of: want) != nil)")
    print("---- code script ----")
    print(cs, terminator: "")
    print("---------------------")
    exit(html.contains("passcode") ? 0 : 1)
}

// --snapshot <png>：把界面渲染成 PNG，便于核对版式（与 desktop-app 同法）
if let idx = CommandLine.arguments.firstIndex(of: "--snapshot"), idx + 1 < CommandLine.arguments.count {
    app.finishLaunching()
    delegate.buildUI()
    delegate.devs = [(ip: "192.168.31.1", note: "中枢极客版 · 取码页未部署"),
                    (ip: "192.168.31.100", note: "中枢极客版 · 取码页已部署")]
    delegate.renderRows()
    delegate.selectRow(1)   // 快照演示：选中第 2 行，展示整行高亮反馈
    delegate.statusLbl.stringValue = "发现 2 台中枢设备"
    delegate.log("就绪 v\(kAppVersion)。仅适用自带官方中枢并已启用的路由器（如 BE3600 家庭套装版 / RN04）。", .dim)
    delegate.log("本机 OpenSSH 客户端就绪", .ok)
    delegate.log("192.168.31.1  中枢极客版 · 取码页未部署", .ok)
    delegate.log("① 测试 SSH 登录 192.168.31.1:22 …")
    delegate.log("SSH 登录成功。armv7l / RD2182", .ok)
    delegate.log("取码成功！本次登录码：123456（旧码已作废，仅供验证）", .ok)
    delegate.centerAndTop()
    let cv = delegate.win.contentView!
    func forceLayer(_ v: NSView) { v.wantsLayer = true; v.subviews.forEach(forceLayer) }
    forceLayer(cv)
    delegate.win.layoutIfNeeded()
    cv.layoutSubtreeIfNeeded()
    func forceDisplay(_ v: NSView) { v.displayIfNeeded(); v.subviews.forEach(forceDisplay) }
    forceDisplay(cv)
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    cv.display()
    if CommandLine.arguments.contains("--dump") {
        func dump(_ v: NSView, _ d: Int) {
            let s = String(repeating: "  ", count: d)
            let extra = (v is NSTextField) ? " '\((v as! NSTextField).stringValue.prefix(20))'" : ""
            FileHandle.standardError.write("\(s)\(type(of: v)) \(NSStringFromRect(v.frame))\(extra)\n".data(using: .utf8)!)
            v.subviews.forEach { dump($0, d + 1) }
        }
        dump(cv, 0)
    }
    guard let rep = cv.bitmapImageRepForCachingDisplay(in: cv.bounds) else { exit(2) }
    cv.cacheDisplay(in: cv.bounds, to: rep)
    if let d = rep.representation(using: .png, properties: [:]) {
        try? d.write(to: URL(fileURLWithPath: CommandLine.arguments[idx + 1]))
        print("snapshot written")
    }
    exit(0)
}

app.run()
