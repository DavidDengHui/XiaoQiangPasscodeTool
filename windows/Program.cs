// ============================================================
//  XiaoQiang Passcode Tool — 官方原版中枢 · 取码页一键刷入
//  版式与 XiaoQiangSSHTool 一致：迷你紧凑深色窗体、系统圆角按钮、
//  标题行右侧版本号、局域网自动扫描（8086 极客端口 → 确认中枢）。
//  单文件 C# WinForms，系统自带 csc.exe 编译，绿色单 EXE，素材全内嵌。
//  仅用 .NET Framework 4.x 自带库 + 系统 OpenSSH 客户端（ssh/scp）。
//
//  部署逻辑与《教程1-官方原版中枢设备.md》一致（r804/RN04 真机验证）：
//   1. SSH 密码登录（SSH_ASKPASS 方式，不落盘密码）
//   2. 检查 fcgi-cgi / spawn-fcgi / nginx / 中枢容器（busybox init）
//   3. 生成并上传 97-cg8087.conf + index.html + cgi-bin/code（自动探测容器版）
//   4. 安装 conf 到 /etc/nginx/conf.d/ 并 nginx -t && reload（失败自动回滚）
//   5. 可选：/data/auto_run 或 cron 自愈（重启后自动补回 conf）
//   6. curl 本机取码接口验证，返回真实登录码
// ============================================================
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyTitle("XiaoQiang Passcode Tool")]
[assembly: System.Reflection.AssemblyProduct("XiaoQiang Passcode Tool")]
[assembly: System.Reflection.AssemblyDescription("官方原版中枢 · 取码页一键刷入")]
[assembly: System.Reflection.AssemblyVersion("2.0.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("2.0.0.0")]

static class Program
{
    [STAThread]
    static void Main()
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.Run(new MainForm());
    }
}

// ---------------- 核心：SSH / SCP / 素材 ----------------
static class Core
{
    public struct R { public int code; public string output; public R(int c, string o) { code = c; output = o; } }

    // 并发时每个调用用独立的 askpass 临时文件，避免互相覆盖
    static int askSeq = 0;

    public static string FindTool(string name)
    {
        foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';'))
        {
            try
            {
                var f = Path.Combine(dir.Trim(), name + ".exe");
                if (File.Exists(f)) return f;
            }
            catch { }
        }
        var sys = Path.Combine(Environment.GetEnvironmentVariable("WINDIR") ?? @"C:\Windows",
                               @"System32\OpenSSH\" + name + ".exe");
        return File.Exists(sys) ? sys : null;
    }

    public static R Run(string exe, string args, int timeoutMs, string envJson = null)
    {
        try
        {
            var psi = new ProcessStartInfo(exe, args)
            {
                RedirectStandardOutput = true, RedirectStandardError = true,
                UseShellExecute = false, CreateNoWindow = true
            };
            if (envJson != null)
                foreach (var kv in envJson.Split('\u0001'))
                {
                    var p = kv.Split(new[] { '\u0002' }, 2);
                    if (p.Length == 2) psi.Environment[p[0]] = p[1];
                }
            using (var p = Process.Start(psi))
            {
                var o = new StringBuilder(); var e = new StringBuilder();
                var t1 = Task.Run(() => o.Append(p.StandardOutput.ReadToEnd()));
                var t2 = Task.Run(() => e.Append(p.StandardError.ReadToEnd()));
                if (!p.WaitForExit(timeoutMs)) { try { p.Kill(); } catch { } return new R(-2, "timeout"); }
                Task.WaitAll(t1, t2);
                return new R(p.ExitCode, (o + "\n" + e).ToString().Trim());
            }
        }
        catch (Exception ex) { return new R(-1, ex.Message); }
    }

    // 密码经环境变量传给 askpass 批处理，不写入磁盘、不出现在命令行
    static string AskpassEnv(string pwd, out string askpassPath)
    {
        askpassPath = Path.Combine(Path.GetTempPath(),
            "xqpt_askpass_" + Interlocked.Increment(ref askSeq) + ".bat");
        File.WriteAllText(askpassPath, "@echo off\r\necho %GPF_PW%\r\n");
        return "SSH_ASKPASS\u0002" + askpassPath + "\u0001SSH_ASKPASS_REQUIRE\u0002force\u0001GPF_PW\u0002" + pwd;
    }

    static string CommonOpts(int port)
    {
        return "-o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa " +
               "-o PubkeyAuthentication=no -o PreferredAuthentications=password -o NumberOfPasswordPrompts=1 " +
               "-o StrictHostKeyChecking=no -o UserKnownHostsFile=NUL -o LogLevel=ERROR -o ConnectTimeout=8 " +
               "-P " + port + " ";
    }

    public static R Ssh(string ip, int port, string pwd, string cmd, int ms = 45000)
    {
        var ssh = FindTool("ssh");
        if (ssh == null) return new R(-1, "找不到 ssh.exe（设置→应用→可选功能→添加 OpenSSH 客户端）");
        string askpass; var env = AskpassEnv(pwd, out askpass);
        // scp 用 -P，ssh 用 -p
        var opts = CommonOpts(port).Replace("-P ", "-p ");
        var r = Run("\"" + ssh + "\"", opts + "root@" + ip + " \"" + cmd.Replace("\"", "\\\"") + "\"", ms, env);
        try { File.Delete(askpass); } catch { }
        return r;
    }

    public static R Scp(string ip, int port, string pwd, string localFile, string remotePath, int ms = 60000)
    {
        var scp = FindTool("scp");
        if (scp == null) return new R(-1, "找不到 scp.exe（设置→应用→可选功能→添加 OpenSSH 客户端）");
        string askpass; var env = AskpassEnv(pwd, out askpass);
        // 路由器多为 dropbear（无 sftp-server），需 -O 走传统 SCP 协议；
        // 老版 OpenSSH（<9.0）无 -O 且默认即传统协议，报错时去掉 -O 重试
        var opts = CommonOpts(port).Replace("-o UserKnownHostsFile=NUL", "-o UserKnownHostsFile=NUL -O");
        var tail = "\"" + localFile + "\" root@" + ip + ":\"" + remotePath + "\"";
        var r = Run("\"" + scp + "\"", opts + tail, ms, env);
        if (r.code != 0 && r.output.IndexOf("unknown option", StringComparison.OrdinalIgnoreCase) >= 0)
            r = Run("\"" + scp + "\"", CommonOpts(port) + tail, ms, env);
        try { File.Delete(askpass); } catch { }
        return r;
    }

    public static bool PortOpen(string ip, int port, int ms = 2000)
    {
        try { using (var c = new TcpClient()) return c.ConnectAsync(ip, port).Wait(ms) && c.Connected; }
        catch { return false; }
    }

    public static string Gateway()
    {
        try
        {
            foreach (var n in System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces())
            {
                if (n.OperationalStatus != System.Net.NetworkInformation.OperationalStatus.Up) continue;
                foreach (var g in n.GetIPProperties().GatewayAddresses)
                    if (g.Address.AddressFamily == AddressFamily.InterNetwork) return g.Address.ToString();
            }
        }
        catch { }
        return null;
    }

    // 只读抓取（含响应头）：扫描时确认 8086 是否极客页，不调用取码接口
    public static string HttpHead(string url, int timeoutMs = 4000, int maxBytes = 4096)
    {
        try
        {
            var r = (HttpWebRequest)WebRequest.Create(url);
            r.Timeout = timeoutMs; r.ReadWriteTimeout = timeoutMs;
            using (var resp = (HttpWebResponse)r.GetResponse())
            {
                var sb = new StringBuilder(resp.Headers.ToString());
                using (var st = resp.GetResponseStream())
                {
                    var buf = new byte[maxBytes];
                    int n = st.Read(buf, 0, buf.Length);
                    sb.Append(Encoding.UTF8.GetString(buf, 0, n));
                }
                return sb.ToString();
            }
        }
        catch { return ""; }
    }

    public static string[] SubnetTargets(string gw)
    {
        var list = new List<string>();
        if (!string.IsNullOrEmpty(gw)) list.Add(gw);
        list.Add("192.168.31.1");
        if (!string.IsNullOrEmpty(gw))
        {
            var base3 = string.Join(".", gw.Split('.').Take(3));
            for (int i = 1; i < 255; i++) list.Add(base3 + "." + i);
        }
        return list.Distinct().ToArray();
    }

    // ---------- 内嵌素材（与 r804 真机一致；{IP} 为占位符） ----------
    public const string Conf =
@"server {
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
";

    // 新版极简取码页（大数字/深浅色/手机自适应）作为资源内嵌，
    // 与 get_passcode/新版取码页/index.html 及两台路由器线上版本逐字节一致
    public static string Html(string ip)
    {
        var asm = System.Reflection.Assembly.GetExecutingAssembly();
        using (var s = asm.GetManifestResourceStream("page.html"))
        using (var r = new StreamReader(s, new UTF8Encoding(false)))
            return r.ReadToEnd();
    }

    // 自动探测容器版取码脚本（不写死 PID，重启后无需修改）
    // 用运行时拼接生成，保证 sed 表达式与 r804 真机原版逐字符一致
    public static string CodeScript()
    {
        var q = "\""; var b = "\\";
        var sedP = "s/.*" + b + q + "passcode" + b + q + ":" + b + q + b + "([0-9]*" + b + ")" + b + q + ".*/" + b + "1/p";
        var sedU = "s/.*" + b + q + "url" + b + q + ":" + b + q + b + "([^" + b + q + "]*" + b + ")" + b + q + ".*/" + b + "1/p";
        var sb = new StringBuilder();
        sb.AppendLine("#!/bin/sh");
        sb.AppendLine("echo " + q + "Content-Type: application/json" + q);
        sb.AppendLine("echo " + q + "Cache-Control: no-store" + q);
        sb.AppendLine("echo " + q + q);
        sb.AppendLine("PID=$(ps w | grep " + q + "busybox init" + q + " | grep -v grep | awk '{print $1}' | head -1)");
        sb.AppendLine("if [ -z " + q + "$PID" + q + " ]; then");
        sb.AppendLine("  printf '{" + q + "error" + q + ":" + q + "central container not found" + q + "}" + b + "n'");
        sb.AppendLine("  exit 0");
        sb.AppendLine("fi");
        sb.AppendLine("R=$(chroot /proc/$PID/root /usr/bin/mips_callapi --topic local/autoWebConfig/getCentralLinkInfo --timeout 8000 2>/dev/null)");
        sb.AppendLine("P=$(echo " + q + "$R" + q + " | sed -n " + q + sedP + q + ")");
        sb.AppendLine("U=$(echo " + q + "$R" + q + " | sed -n " + q + sedU + q + ")");
        sb.AppendLine("if [ -n " + q + "$P" + q + " ]; then");
        sb.AppendLine("  printf " + q + "{" + b + q + "passcode" + b + q + ":" + b + q + "%s" + b + q + "," + b + q + "url" + b + q + ":" + b + q + "%s" + b + q + "}" + b + "n" + q + " " + q + "$P" + q + " " + q + "$U" + q);
        sb.AppendLine("else");
        sb.AppendLine("  printf " + q + "{" + b + q + "error" + b + q + ":" + b + q + "central not ready" + b + q + "}" + b + "n" + q);
        sb.AppendLine("fi");
        return sb.ToString();
    }

    public const string Restore =
@"#!/bin/sh
# 取码页自愈：conf 丢失时从 /data 补回并 reload（校验失败自动撤销）
REL=/etc/nginx/conf.d/97-cg8087.conf
SRC=/data/other/cg8087/97-cg8087.conf
if [ ! -f ""$REL"" ] && [ -f ""$SRC"" ]; then
  cp ""$SRC"" ""$REL""
  if nginx -t >/dev/null 2>&1; then
    nginx -s reload >/dev/null 2>&1
  else
    rm -f ""$REL""
  fi
fi
exit 0
";

    public static string WriteTemp(string name, string content)
    {
        var p = Path.Combine(Path.GetTempPath(), "gpf_" + name);
        // 路由器是 Linux：统一 LF、UTF-8 无 BOM
        File.WriteAllText(p, content.Replace("\r\n", "\n"), new UTF8Encoding(false));
        return p;
    }
}

// ---------------- 界面（版式与 XiaoQiangSSHTool 一致） ----------------
public class Dev
{
    public string ip = "", note = "";
    public override string ToString() { return string.Format("{0,-16} {1}", ip, note); }
}

public class MainForm : Form
{
    public const string AppVersion = "2.0.0";

    [DllImport("dwmapi.dll")]
    static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int val, int size);
    const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20, DWMWA_USE_IMMERSIVE_DARK_MODE_OLD = 19,
              DWMWA_CAPTION_COLOR = 35, DWMWA_TEXT_COLOR = 36, DWMWA_BORDER_COLOR = 34;

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);
    const int EM_SETCUEBANNER = 0x1501;
    static void SetCue(TextBox t, string text)
    {
        if (t.IsHandleCreated) SendMessage(t.Handle, EM_SETCUEBANNER, IntPtr.Zero, text);
        else t.HandleCreated += (s, e) => SendMessage(t.Handle, EM_SETCUEBANNER, IntPtr.Zero, text);
    }

    static Color C_OK = Color.FromArgb(158, 206, 106), C_ERR = Color.FromArgb(247, 118, 142),
               C_WARN = Color.FromArgb(224, 175, 104), C_DIM = Color.FromArgb(120, 130, 150),
               C_HL = Color.FromArgb(187, 154, 247), C_BG = Color.FromArgb(15, 17, 21),
               C_PANEL = Color.FromArgb(23, 27, 36), C_TEXT = Color.FromArgb(230, 233, 239);

    TextBox ipBox, portBox, pwdBox;
    CheckBox healChk;
    Button runBtn, scanBtn, verifyBtn, openBtn, uninstallBtn;
    RichTextBox logBox;
    ListBox devList;
    Label statusLbl;
    bool busy = false;
    List<Dev> devs = new List<Dev>();

    public MainForm()
    {
        Text = "XiaoQiang Passcode Tool";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false; MinimizeBox = true;
        StartPosition = FormStartPosition.CenterScreen;
        TopMost = true;
        ClientSize = new Size(520, 560);
        BackColor = C_PANEL;
        Font = new Font("Microsoft YaHei UI", 9f);
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

        int y = 14;
        AddLabel("中枢取码页 · 一键刷入", 12.5f, true, 14, y, 380, 22, C_TEXT);
        var ver = AddLabel("v" + AppVersion, 8.5f, false, 430, y + 6, 74, 16, C_DIM);
        ver.TextAlign = ContentAlignment.MiddleRight;
        y += 30;

        scanBtn = AddButton("扫描局域网", 14, y, 104);
        scanBtn.Click += (s, e) => DoScan();
        statusLbl = AddLabel("未扫描", 9f, false, 126, y + 6, 380, 18, C_DIM);
        y += 34;

        devList = new ListBox
        {
            Left = 14, Top = y, Width = 492, Height = 64,
            BackColor = C_BG, ForeColor = C_TEXT,
            Font = new Font("Consolas", 9.5f), BorderStyle = BorderStyle.FixedSingle,
            IntegralHeight = false
        };
        devList.SelectedIndexChanged += (s, e) =>
        {
            if (devList.SelectedIndex >= 0 && devList.SelectedIndex < devs.Count)
                ipBox.Text = devs[devList.SelectedIndex].ip;
        };
        Controls.Add(devList);
        y += 72;

        y = AddField("目标 IP", ref y, out ipBox, "扫描后自动选中，也可手填 IP 或域名");
        y = AddField("root 密码", ref y, out pwdBox, "SSH 登录密码，本工具不改动路由器密码", true);
        // 第三排：端口 + 自愈选项同一行，保持紧凑
        var pl = new Label
        {
            Text = "SSH 端口", Left = 14, Top = y + 7, Width = 90, Height = 18,
            ForeColor = C_TEXT, AutoSize = false, BackColor = Color.Transparent,
            TextAlign = ContentAlignment.MiddleRight
        };
        portBox = new TextBox
        {
            Left = 110, Top = y, Width = 70, Height = 28, Text = "22",
            BackColor = C_BG, ForeColor = C_TEXT, BorderStyle = BorderStyle.FixedSingle,
            Font = new Font("Consolas", 10f)
        };
        healChk = new CheckBox
        {
            Text = "重启自愈（推荐）", Left = 200, Top = y + 5, AutoSize = true,
            Checked = true, ForeColor = C_TEXT, BackColor = Color.Transparent
        };
        Controls.Add(pl); Controls.Add(portBox); Controls.Add(healChk);
        y += 32;

        runBtn = AddButton("一键刷入", 14, y, 96); runBtn.Click += async (s, e) => await DoFlash();
        verifyBtn = AddButton("仅验证取码", 116, y, 96); verifyBtn.Click += async (s, e) => await DoVerify();
        openBtn = AddButton("打开取码页", 218, y, 96);
        openBtn.Click += (s, e) => { var ip = ipBox.Text.Trim(); if (ip.Length > 0) try { Process.Start("http://" + ip + ":8087/"); } catch { } };
        uninstallBtn = AddButton("卸载", 320, y, 60); uninstallBtn.Click += async (s, e) => await DoUninstall();
        y += 38;

        logBox = new RichTextBox
        {
            Left = 14, Top = y, Width = 492, Height = ClientSize.Height - y - 12,
            Multiline = true, ReadOnly = true, ScrollBars = RichTextBoxScrollBars.Vertical,
            BackColor = C_BG, ForeColor = Color.FromArgb(170, 180, 200),
            Font = new Font("Consolas", 9f), BorderStyle = BorderStyle.FixedSingle,
            DetectUrls = false, WordWrap = true
        };
        Controls.Add(logBox);

        Shown += (s, e) =>
        {
            ApplyDarkTitleBar();
            TopMost = false; Activate();
            var gw = Core.Gateway();
            if (gw != null) ipBox.Text = gw;
            Log("就绪 v" + AppVersion + "。仅适用自带官方中枢并已启用的路由器（如 BE3600 家庭套装版）。", C_DIM);
            Log("扫描只读探测 8086 极客页，不会触发取码；也可手填 IP/域名。SSH 需已开启。", C_DIM);
            if (Core.FindTool("ssh") != null && Core.FindTool("scp") != null)
                Log("本机 OpenSSH 客户端就绪", C_OK);
            else
                Log("未找到 ssh / scp：设置 → 应用 → 可选功能 → 添加 OpenSSH 客户端", C_WARN);
        };
    }

    void ApplyDarkTitleBar()
    {
        try
        {
            var h = Handle; int on = 1;
            if (DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE, ref on, sizeof(int)) != 0)
                DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE_OLD, ref on, sizeof(int));
            if (Environment.OSVersion.Version.Build >= 22000)
            {
                int caption = ColorTranslator.ToWin32(C_PANEL);
                int textCol = ColorTranslator.ToWin32(C_TEXT);
                DwmSetWindowAttribute(h, DWMWA_CAPTION_COLOR, ref caption, sizeof(int));
                DwmSetWindowAttribute(h, DWMWA_BORDER_COLOR, ref caption, sizeof(int));
                DwmSetWindowAttribute(h, DWMWA_TEXT_COLOR, ref textCol, sizeof(int));
            }
        }
        catch { }
    }

    Label AddLabel(string t, float size, bool bold, int x, int y, int w, int h, Color c)
    {
        var l = new Label
        {
            Text = t, Left = x, Top = y, Width = w, Height = h,
            ForeColor = c, AutoSize = false, BackColor = Color.Transparent,
            TextAlign = ContentAlignment.MiddleLeft
        };
        l.Font = new Font(Font.FontFamily, size, bold ? FontStyle.Bold : FontStyle.Regular);
        Controls.Add(l); return l;
    }
    Button AddButton(string t, int x, int y, int w)
    {
        var b = new Button
        {
            Text = t, Left = x, Top = y, Width = w, Height = 30,
            FlatStyle = FlatStyle.System, UseVisualStyleBackColor = true
        };
        Controls.Add(b); return b;
    }
    int AddField(string name, ref int y, out TextBox box, string ph, bool secret = false)
    {
        var l = new Label
        {
            Text = name, Left = 14, Top = y + 7, Width = 90, Height = 18,
            ForeColor = C_TEXT, AutoSize = false, BackColor = Color.Transparent,
            TextAlign = ContentAlignment.MiddleRight
        };
        var tb = new TextBox
        {
            Left = 110, Top = y, Width = 396, Height = 28,
            BackColor = C_BG, ForeColor = C_TEXT, BorderStyle = BorderStyle.FixedSingle,
            UseSystemPasswordChar = secret
        };
        if (!secret) tb.Font = new Font("Consolas", 10f);
        SetCue(tb, ph);
        Controls.Add(l); Controls.Add(tb);
        box = tb; y += 32;
        return y;
    }

    void Log(string msg, Color? c = null)
    {
        if (InvokeRequired) { BeginInvoke(new Action(() => Log(msg, c))); return; }
        logBox.SelectionStart = logBox.TextLength;
        logBox.SelectionLength = 0;
        logBox.SelectionColor = c ?? C_TEXT;
        logBox.AppendText(DateTime.Now.ToString("HH:mm:ss") + "  " + msg + "\r\n");
        logBox.SelectionColor = logBox.ForeColor;
        logBox.ScrollToCaret();
    }
    void Ok(string m) { Log(m, C_OK); }
    void Err(string m) { Log(m, C_ERR); }
    void Status(string m) { if (InvokeRequired) { BeginInvoke(new Action(() => statusLbl.Text = m)); } else statusLbl.Text = m; }

    void SetBusy(bool b)
    {
        busy = b;
        if (InvokeRequired) { BeginInvoke(new Action(() => SetBusy(b))); return; }
        runBtn.Enabled = verifyBtn.Enabled = uninstallBtn.Enabled = scanBtn.Enabled = !b;
        runBtn.Text = b ? "执行中…" : "一键刷入";
        Cursor = b ? Cursors.WaitCursor : Cursors.Default;
    }

    // 扫描：找开放 8086 的设备 → 读首页确认是米家极客版（只读，不取码）
    void DoScan()
    {
        if (busy) return; SetBusy(true); Status("扫描中…");
        Task.Run(() =>
        {
            var found = new List<Dev>();
            var targets = Core.SubnetTargets(Core.Gateway());
            int done = 0, total = targets.Length;
            var opts = new ParallelOptions { MaxDegreeOfParallelism = 60 };
            Parallel.For(0, total, opts, i =>
            {
                var ip = targets[i];
                var n = Interlocked.Increment(ref done);
                if (n % 40 == 0) BeginInvoke(new Action(() => Status("扫描中 " + n + "/" + total)));
                if (!Core.PortOpen(ip, 8086, 900)) return;
                var head = Core.HttpHead("http://" + ip + ":8086/", 4000);
                if (head.IndexOf("米家自动化极客版") < 0 &&
                    head.IndexOf("x-mijia-geek-version", StringComparison.OrdinalIgnoreCase) < 0) return;
                var d = new Dev
                {
                    ip = ip,
                    note = "中枢极客版" + (Core.PortOpen(ip, 8087, 700) ? " · 取码页已部署" : " · 取码页未部署")
                };
                lock (found) found.Add(d);
            });
            devs = found.OrderBy(d => { Version v; return Version.TryParse(d.ip, out v) ? v : new Version(0, 0); }).ToList();
            BeginInvoke(new Action(() =>
            {
                devList.Items.Clear();
                foreach (var d in devs) devList.Items.Add(d.ToString());
                Status("发现 " + devs.Count + " 台中枢设备");
                if (devs.Count > 0) { devList.SelectedIndex = 0; foreach (var d in devs) Log(d.ip + "  " + d.note, C_OK); }
                else Log("未发现中枢设备，请手填 IP 或域名", C_WARN);
                SetBusy(false);
            }));
        });
    }

    bool CheckInputs(out string ip, out int port, out string pwd)
    {
        ip = ipBox.Text.Trim(); port = 22; pwd = pwdBox.Text;
        if (ip.Length == 0) { Err("请先扫描选择设备，或手动填写 IP / 域名。"); return false; }
        if (!int.TryParse(portBox.Text.Trim(), out port) || port < 1 || port > 65535) { Err("SSH 端口无效。"); return false; }
        if (pwd.Length == 0) { Err("请填写 root 密码（本工具用密码登录，不改路由器密码）。"); return false; }
        if (Core.FindTool("ssh") == null || Core.FindTool("scp") == null)
        { Err("缺少 OpenSSH 客户端：设置→应用→可选功能→添加「OpenSSH 客户端」。"); return false; }
        return true;
    }

    async Task DoFlash()
    {
        if (busy) return;
        string ip; int port; string pwd;
        if (!CheckInputs(out ip, out port, out pwd)) return;
        SetBusy(true);
        bool heal = healChk.Checked;
        await Task.Run(() =>
        {
            try { Flash(ip, port, pwd, heal); }
            catch (Exception ex) { Err("异常：" + ex.Message); Status("失败"); }
        });
        SetBusy(false);
    }

    void Flash(string ip, int port, string pwd, bool heal)
    {
        Status("连接测试…");
        Log("① 测试 SSH 登录 " + ip + ":" + port + " …");
        var probe = Core.Ssh(ip, port, pwd, "echo GPF_OK; uname -m; cat /proc/xiaoqiang/model 2>/dev/null", 25000);
        if (!probe.output.Contains("GPF_OK"))
        {
            Err("SSH 登录失败：" + probe.output);
            Err("请检查：IP/端口/密码是否正确；路由器 SSH 是否已开启。");
            Status("SSH 登录失败"); return;
        }
        Ok("SSH 登录成功。" + probe.output.Replace("GPF_OK", "").Trim().Replace("\n", " / "));

        Log("② 检查依赖与中枢容器…");
        var chk = Core.Ssh(ip, port, pwd,
            "ls /usr/bin/fcgi-cgi /usr/bin/spawn-fcgi >/dev/null 2>&1 && echo DEP_OK; " +
            "netstat -ltn 2>/dev/null | grep -q ':8920 ' && echo FCGI_UP; " +
            "ps w | grep 'busybox init' | grep -v grep | head -1 | sed 's/^ *//' | cut -d' ' -f1 | sed 's/^/CENTRAL_PID=/'");
        if (!chk.output.Contains("DEP_OK"))
        {
            Err("路由器缺少 fcgi-cgi/spawn-fcgi。本工具面向自带这些组件的官方固件；");
            Err("如确认机型支持，请按资料包《教程1》第 1 步手工补装二进制后重试。");
            Status("依赖缺失"); return;
        }
        Ok("fcgi-cgi / spawn-fcgi 存在。");
        if (!chk.output.Contains("FCGI_UP"))
        {
            Log("fcgi-cgi 未运行，重启 nginx 服务拉起…");
            Core.Ssh(ip, port, pwd, "/etc/init.d/nginx restart >/dev/null 2>&1; sleep 2; netstat -ltn | grep -q ':8920 ' && echo FCGI_UP");
        }
        string pid = null;
        foreach (var line in chk.output.Split('\n'))
            if (line.Contains("CENTRAL_PID=")) pid = line.Split('=')[1].Trim();
        if (pid == null || pid.Length == 0)
        {
            Err("未发现官方中枢容器（busybox init 进程）。请确认本机自带中枢且已在米家中启用。");
            Status("中枢容器未运行"); return;
        }
        Ok("官方中枢容器运行中，PID=" + pid + "（脚本采用自动探测，重启后无需修改）。");

        Log("③ 生成并上传取码页文件…");
        var fConf = Core.WriteTemp("97-cg8087.conf", Core.Conf);
        var fHtml = Core.WriteTemp("index.html", Core.Html(ip));
        var fCode = Core.WriteTemp("code", Core.CodeScript());
        var fRest = Core.WriteTemp("31_passcode_restore.sh", Core.Restore);
        Core.Ssh(ip, port, pwd, "mkdir -p /data/other/cg8087/www/cgi-bin");
        var u1 = Core.Scp(ip, port, pwd, fConf, "/data/other/cg8087/97-cg8087.conf");
        var u2 = Core.Scp(ip, port, pwd, fHtml, "/data/other/cg8087/www/index.html");
        var u3 = Core.Scp(ip, port, pwd, fCode, "/data/other/cg8087/www/cgi-bin/code");
        if (u1.code != 0 || u2.code != 0 || u3.code != 0)
        {
            Err("上传失败：" + u1.output + " " + u2.output + " " + u3.output);
            Status("上传失败"); return;
        }
        Ok("三个文件已上传到 /data/other/cg8087/。");

        Log("④ 安装 nginx 配置并生效…");
        var inst = Core.Ssh(ip, port, pwd,
            "chmod 755 /data/other/cg8087/www/cgi-bin/code; " +
            "cp /data/other/cg8087/97-cg8087.conf /etc/nginx/conf.d/97-cg8087.conf; " +
            "if nginx -t >/dev/null 2>&1; then nginx -s reload && echo NGINX_OK; " +
            "else rm -f /etc/nginx/conf.d/97-cg8087.conf; echo NGINX_CONF_BAD; fi");
        if (!inst.output.Contains("NGINX_OK"))
        {
            Err("nginx 配置校验失败，已自动撤销，未影响路由器现有服务。输出：" + inst.output);
            Status("nginx 校验失败"); return;
        }
        Ok("nginx 已加载取码页配置（8087 端口）。");

        if (heal)
        {
            Log("⑤ 配置重启自愈…");
            Core.Scp(ip, port, pwd, fRest, "/data/other/cg8087/31_passcode_restore.sh");
            var h = Core.Ssh(ip, port, pwd,
                "chmod 755 /data/other/cg8087/31_passcode_restore.sh; " +
                "if [ -d /data/auto_run ] && [ -f /data/auto_run/auto_run.sh ]; then " +
                "  cp /data/other/cg8087/31_passcode_restore.sh /data/auto_run/; echo HEAL_AUTORUN; " +
                "else " +
                "  grep -q 31_passcode_restore /etc/crontabs/root 2>/dev/null || " +
                "  echo '*/1 * * * * /bin/sh /data/other/cg8087/31_passcode_restore.sh >/dev/null 2>&1' >> /etc/crontabs/root; " +
                "  kill -HUP $(pidof crond) 2>/dev/null; echo HEAL_CRON; " +
                "fi");
            if (h.output.Contains("HEAL_AUTORUN")) Ok("自愈已挂入 /data/auto_run（随现有加载器每分钟执行）。");
            else if (h.output.Contains("HEAL_CRON")) Ok("自愈已写入 crontab（每分钟检查补回）。");
            else Log("自愈配置结果不确定：" + h.output, Color.Gray);
        }

        Log("⑥ 验证取码接口…");
        Verify(ip, port, pwd);
        foreach (var f in new[] { fConf, fHtml, fCode, fRest }) try { File.Delete(f); } catch { }
    }

    void Verify(string ip, int port, string pwd)
    {
        var v = Core.Ssh(ip, port, pwd, "curl -s --max-time 12 'http://127.0.0.1:8087/cgi-bin/code'", 30000);
        var m = System.Text.RegularExpressions.Regex.Match(v.output, "\"passcode\":\"([0-9]+)\"");
        if (m.Success)
        {
            Ok("取码成功！本次登录码：" + m.Groups[1].Value + "（旧码已作废，仅供验证）");
            Ok("浏览器打开 http://" + ip + ":8087/ 点按钮取新码 → http://" + ip + ":8086/ 登录。");
            Status("部署完成 ✔  取码页：http://" + ip + ":8087/");
        }
        else if (v.output.Contains("central"))
        {
            Err("页面已就绪，但中枢接口未返回登录码：" + v.output);
            Err("多为中枢未完全启动，稍后在网页上重试；持续失败请在米家中确认中枢已启用。");
            Status("页面已装好，中枢待就绪");
        }
        else
        {
            Err("验证未通过：" + v.output);
            Status("验证失败");
        }
    }

    async Task DoVerify()
    {
        if (busy) return;
        string ip; int port; string pwd;
        if (!CheckInputs(out ip, out port, out pwd)) return;
        SetBusy(true);
        await Task.Run(() => { Log("验证取码接口…"); Verify(ip, port, pwd); });
        SetBusy(false);
    }

    async Task DoUninstall()
    {
        if (busy) return;
        string ip; int port; string pwd;
        if (!CheckInputs(out ip, out port, out pwd)) return;
        if (MessageBox.Show("将移除取码页 nginx 配置与自愈任务（/data 下文件保留）。继续？",
            "确认卸载", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return;
        SetBusy(true);
        await Task.Run(() =>
        {
            Log("卸载取码页…");
            var r = Core.Ssh(ip, port, pwd,
                "rm -f /etc/nginx/conf.d/97-cg8087.conf /data/auto_run/31_passcode_restore.sh; " +
                "sed -i '/31_passcode_restore/d' /etc/crontabs/root 2>/dev/null; " +
                "kill -HUP $(pidof crond) 2>/dev/null; " +
                "nginx -t >/dev/null 2>&1 && nginx -s reload && echo UNINST_OK");
            if (r.output.Contains("UNINST_OK")) { Ok("已卸载并 reload。/data/other/cg8087/ 文件保留，可随时重刷。"); Status("已卸载"); }
            else Err("卸载结果不确定：" + r.output);
        });
        SetBusy(false);
    }
}