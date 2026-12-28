using System;
using System.Drawing;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

[assembly: System.Reflection.AssemblyVersion("0.3.0.0")]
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
        var view = new WebView2 { Dock = DockStyle.Fill, AllowExternalDrop = false };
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
                if (!e.Uri.StartsWith(Origin + "/", StringComparison.Ordinal)
                    || (e.PermissionKind != CoreWebView2PermissionKind.Camera &&
                        e.PermissionKind != CoreWebView2PermissionKind.Microphone))
                    e.State = CoreWebView2PermissionState.Deny;
            };
            core.WebMessageReceived += async (s, e) => {
                if (e.Source != Origin + "/index.html" || view != browser) return;
                string msg = e.TryGetWebMessageAsString();
                if (msg.StartsWith("notify:")) {
                    tray.ShowBalloonTip(4000, "WenHeChat", msg.Substring(7), ToolTipIcon.Info);
                } else if (msg.StartsWith("proxy:") && Valid(msg.Substring(6))) {
                    try { await Open(msg.Substring(6)); } catch (Exception ex) { Report(ex); }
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
