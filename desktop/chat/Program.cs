using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

[assembly: System.Reflection.AssemblyVersion("0.5.9.0")]
[assembly: System.Reflection.AssemblyTitle("WenHeChat")]
[assembly: System.Reflection.AssemblyProduct("WenHeChat")]

sealed class ChatWindow : Form
{
    const string Origin = "https://chat-desktop.invalid";
    readonly string home = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                        "WenheBlue", "Chat");
    readonly NotifyIcon tray = new NotifyIcon();
    WebView2 browser;
    string activeProxy = "";
    string proxyFile { get { return Path.Combine(home, "proxy.txt"); } }

    [STAThread]
    static void Main()
    {
        ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.Run(new ChatWindow());
    }

    public ChatWindow()
    {
        Text = "WenHeChat";
        Size = new Size(1140, 780);
        MinimumSize = new Size(840, 600);
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = Color.FromArgb(245, 248, 251);
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        tray.Icon = Icon;
        tray.Text = Text;
        tray.Visible = true;
        tray.DoubleClick += Restore;
        tray.BalloonTipClicked += Restore;
        FormClosed += delegate { tray.Dispose(); };
        Shown += async delegate {
            try {
                Directory.CreateDirectory(home);
                await Open(File.Exists(proxyFile) ? File.ReadAllText(proxyFile).Trim() : "");
            } catch (Exception ex) { Report(ex); }
        };
    }

    void Restore(object sender, EventArgs args)
    {
        if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
        Activate();
    }

    static bool Valid(string value)
    {
        if (value == "") return true;
        var m = Regex.Match(value, @"\A[a-zA-Z0-9.-]+:([0-9]{1,5})\z");
        return m.Success && int.Parse(m.Groups[1].Value) > 0 && int.Parse(m.Groups[1].Value) < 65536;
    }

    static bool ValidOrigin(string value)
    {
        Uri uri;
        if (!Uri.TryCreate(value, UriKind.Absolute, out uri)) return false;
        bool local = uri.Scheme == "http" && (uri.Host == "localhost" || uri.Host == "127.0.0.1");
        if (uri.Scheme != "https" && !local) return false;
        return uri.UserInfo == "" && uri.PathAndQuery == "/" && uri.Fragment == "";
    }

    static string Diagnose(string origin, string proxy)
    {
        if (!ValidOrigin(origin)) return "network";
        try {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            var target = new Uri(origin).GetLeftPart(UriPartial.Authority) + "/api/auth/login";
            var req = (HttpWebRequest)WebRequest.Create(target);
            req.Method = "OPTIONS";
            req.Timeout = 5000;
            req.ReadWriteTimeout = 5000;
            req.AllowAutoRedirect = false;
            req.Headers["Origin"] = Origin;
            req.Headers["Access-Control-Request-Method"] = "POST";
            req.Headers["Access-Control-Request-Headers"] = "content-type";
            if (proxy != "") req.Proxy = new WebProxy("http://" + proxy);
            using (var resp = (HttpWebResponse)req.GetResponse()) {
                var allow = resp.Headers["Access-Control-Allow-Origin"] ?? "";
                if (allow != Origin && allow != "*") return "cors";
                return "network";
            }
        } catch (WebException ex) {
            var resp = ex.Response as HttpWebResponse;
            if (resp != null) {
                try {
                    if (resp.StatusCode == HttpStatusCode.Forbidden) {
                        var stream = resp.GetResponseStream();
                        if (stream != null) {
                            using (var reader = new StreamReader(stream, Encoding.UTF8)) {
                                var body = reader.ReadToEnd();
                                if (body.IndexOf("CORS", StringComparison.OrdinalIgnoreCase) >= 0) return "cors";
                            }
                        }
                    }
                } finally { resp.Dispose(); }
            }
            return "network";
        } catch {
            return "network";
        }
    }

    bool updating = false;

    static string ComputeSha256(string filePath)
    {
        using (var sha = SHA256.Create())
        using (var stream = File.OpenRead(filePath)) {
            return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "").ToLowerInvariant();
        }
    }

    static bool ValidHttpsUrl(string value)
    {
        Uri uri;
        if (!Uri.TryCreate(value, UriKind.Absolute, out uri)) return false;
        return uri.Scheme == "https" && uri.Host != "" && uri.UserInfo == "";
    }

    static string EscapePsSingle(string value)
    {
        return value.Replace("'", "''");
    }

    async Task DownloadAndApplyUpdate(CoreWebView2 core, string url, string expectedSha, string version, string proxy)
    {
        if (updating) {
            core.PostWebMessageAsString("updateError:已有更新正在下载中");
            return;
        }
        if (!ValidHttpsUrl(url) || !Regex.IsMatch(expectedSha, @"\A[0-9a-fA-F]{64}\z")
            || !Regex.IsMatch(version, @"\A[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?\z")) {
            core.PostWebMessageAsString("updateError:更新包参数无效，已中止下载");
            return;
        }
        updating = true;
        string tempZip = Path.Combine(Path.GetTempPath(), "WenHeChat-update-" + version + ".zip");
        string stageDir = Path.Combine(Path.GetTempPath(), "WenHeChat-update-" + version);
        try {
            if (Directory.Exists(stageDir)) Directory.Delete(stageDir, true);

            core.PostWebMessageAsString("updateProgress:0");
            string actualSha = await Task.Run(() => {
                // 若此前已下载且通过 SHA-256 校验，直接复用避免重复下载
                if (File.Exists(tempZip)) {
                    try {
                        string cached = ComputeSha256(tempZip);
                        if (string.Equals(cached, expectedSha, StringComparison.OrdinalIgnoreCase)) {
                            return cached;
                        }
                    } catch { }
                    try { File.Delete(tempZip); } catch { }
                }
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                var req = (HttpWebRequest)WebRequest.Create(url);
                req.Method = "GET";
                req.Timeout = 30000;
                req.ReadWriteTimeout = 60000;
                req.AllowAutoRedirect = true;
                req.UserAgent = "WenHeChat-Updater/0.5.9";
                if (proxy != "") req.Proxy = new WebProxy("http://" + proxy);
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var input = resp.GetResponseStream())
                using (var output = File.Create(tempZip)) {
                    long total = resp.ContentLength;
                    byte[] buf = new byte[32768];
                    long readTotal = 0;
                    int lastPct = -1;
                    int n;
                    while ((n = input.Read(buf, 0, buf.Length)) > 0) {
                        output.Write(buf, 0, n);
                        readTotal += n;
                        if (total > 0) {
                            int pct = (int)Math.Min(99, (readTotal * 100L) / total);
                            if (pct != lastPct && (pct - lastPct >= 2 || pct == 99)) {
                                lastPct = pct;
                                int reportPct = pct;
                                BeginInvoke(new Action(() => {
                                    if (!IsDisposed && browser != null && browser.CoreWebView2 == core) {
                                        try { core.PostWebMessageAsString("updateProgress:" + reportPct); } catch { }
                                    }
                                }));
                            }
                        }
                    }
                }
                return ComputeSha256(tempZip);
            });

            if (!string.Equals(actualSha, expectedSha, StringComparison.OrdinalIgnoreCase)) {
                try { File.Delete(tempZip); } catch { }
                core.PostWebMessageAsString("updateError:安装包 SHA-256 校验失败，已删除文件");
                return;
            }

            await Task.Run(() => ZipFile.ExtractToDirectory(tempZip, stageDir));
            if (!File.Exists(Path.Combine(stageDir, "WenHeChat.exe"))) {
                try { File.Delete(tempZip); Directory.Delete(stageDir, true); } catch { }
                core.PostWebMessageAsString("updateError:更新包缺少 WenHeChat.exe，已取消安装");
                return;
            }

            core.PostWebMessageAsString("updateProgress:100");
            core.PostWebMessageAsString("updateReady:" + version);

            var confirm = MessageBox.Show(this,
                "WenHeChat v" + version + " 已下载并通过 SHA-256 安全校验。\n是否立即退出并重启完成更新？",
                "WenHeChat 更新", MessageBoxButtons.YesNo, MessageBoxIcon.Information);
            if (confirm != DialogResult.Yes) return;

            string scriptPath = Path.Combine(Path.GetTempPath(), "WenHeChat-apply-" + version + ".ps1");
            int pid = Process.GetCurrentProcess().Id;
            string appDir = Application.StartupPath;
            string exePath = Path.Combine(appDir, "WenHeChat.exe");
            string ps =
                "$pidToWait = " + pid + "\r\n" +
                "while (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 300 }\r\n" +
                "Copy-Item -Path '" + EscapePsSingle(stageDir) + "\\*' -Destination '" + EscapePsSingle(appDir) + "' -Recurse -Force\r\n" +
                "Start-Process -FilePath '" + EscapePsSingle(exePath) + "'\r\n" +
                "Remove-Item -Path '" + EscapePsSingle(tempZip) + "' -Force -ErrorAction SilentlyContinue\r\n" +
                "Remove-Item -Path '" + EscapePsSingle(stageDir) + "' -Recurse -Force -ErrorAction SilentlyContinue\r\n" +
                "Remove-Item -Path $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue\r\n";
            File.WriteAllText(scriptPath, ps, new UTF8Encoding(false));

            var psi = new ProcessStartInfo {
                FileName = "powershell.exe",
                Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + scriptPath + "\"",
                UseShellExecute = false,
                CreateNoWindow = true
            };
            Process.Start(psi);
            Application.Exit();
        } catch (Exception ex) {
            try { if (File.Exists(tempZip)) File.Delete(tempZip); } catch { }
            try { if (Directory.Exists(stageDir)) Directory.Delete(stageDir, true); } catch { }
            if (!IsDisposed && browser != null && browser.CoreWebView2 == core) {
                try { core.PostWebMessageAsString("updateError:下载更新失败：" + ex.Message.Replace("\r", " ").Replace("\n", " ")); } catch { }
            }
        } finally {
            updating = false;
        }
    }

    async Task Open(string proxy)
    {
        if (!Valid(proxy)) proxy = "";
        string options = proxy == "" ? "" : "--proxy-server=http://" + proxy;
        string profile = "default";
        if (proxy != "") {
            using (var hash = System.Security.Cryptography.SHA256.Create()) {
                profile = BitConverter.ToString(hash.ComputeHash(Encoding.UTF8.GetBytes(proxy))).Replace("-", "");
            }
        }
        var env = await CoreWebView2Environment.CreateAsync(null, Path.Combine(home, profile),
            new CoreWebView2EnvironmentOptions(options));
        var view = new WebView2 { Dock = DockStyle.Fill, AllowExternalDrop = true };
        Controls.Add(view);
        try {
            await view.EnsureCoreWebView2Async(env);
            var core = view.CoreWebView2;
            core.Settings.AreDevToolsEnabled = false;
            core.Settings.AreDefaultContextMenusEnabled = false;
            core.Settings.IsPasswordAutosaveEnabled = false;
            core.Settings.IsGeneralAutofillEnabled = false;
            core.Settings.IsStatusBarEnabled = false;
            core.SetVirtualHostNameToFolderMapping("chat-desktop.invalid",
                Path.Combine(Application.StartupPath, "web"), CoreWebView2HostResourceAccessKind.Deny);
            core.NavigationStarting += (s, e) => { e.Cancel = !e.Uri.StartsWith(Origin + "/", StringComparison.Ordinal); };
            core.NewWindowRequested += (s, e) => { e.Handled = true; };
            core.PermissionRequested += (s, e) => {
                bool allowed = e.Uri.StartsWith(Origin + "/", StringComparison.Ordinal)
                    && (e.PermissionKind == CoreWebView2PermissionKind.Camera ||
                        e.PermissionKind == CoreWebView2PermissionKind.Microphone ||
                        e.PermissionKind == CoreWebView2PermissionKind.ClipboardRead);
                e.State = allowed ? CoreWebView2PermissionState.Allow : CoreWebView2PermissionState.Deny;
            };
            core.WebMessageReceived += async (s, e) => {
                if (e.Source != Origin + "/index.html" || view != browser) return;
                string msg = e.TryGetWebMessageAsString();
                if (msg.StartsWith("notify:")) {
                    tray.ShowBalloonTip(4000, "WenHeChat", msg.Substring(7), ToolTipIcon.Info);
                } else if (msg.StartsWith("proxy:") && Valid(msg.Substring(6))) {
                    try { await Open(msg.Substring(6)); } catch (Exception ex) { Report(ex); }
                } else if (msg.StartsWith("update:")) {
                    string[] parts = msg.Substring(7).Split('|');
                    if (parts.Length == 3) {
                        await DownloadAndApplyUpdate(core, parts[0], parts[1], parts[2], activeProxy);
                    }
                } else if (msg.StartsWith("diagnose:")) {
                    string target = msg.Substring(9);
                    string route = activeProxy;
                    string result = await Task.Run(() => Diagnose(target, route));
                    if (view == browser && !IsDisposed && !view.IsDisposed && view.CoreWebView2 != null) {
                        view.CoreWebView2.PostWebMessageAsString("diag:" + result);
                    }
                }
            };
            await core.AddScriptToExecuteOnDocumentCreatedAsync("window.chatProxy='" + proxy + "';");
            activeProxy = proxy;
            File.WriteAllText(proxyFile, proxy);
            var old = browser;
            browser = view;
            if (old != null) {
                Controls.Remove(old);
                old.Dispose();
            }
            core.Navigate(Origin + "/index.html");
        } catch {
            Controls.Remove(view);
            view.Dispose();
            throw;
        }
    }

    void Report(Exception ex)
    {
        MessageBox.Show(this, "无法启动聊天窗口。请检查 Microsoft Edge WebView2 运行时和网络设置。\n" + ex.Message,
            Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
    }
}
