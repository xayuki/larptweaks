using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace Larptweaks
{
    internal static class Program
    {
        [STAThread]
        private static void Main()
        {
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new ShellWindow());
        }
    }

    internal sealed class ShellWindow : Form
    {
        private const int WM_NCLBUTTONDOWN = 0xA1;
        private const int HTCAPTION = 0x2;

        [DllImport("user32.dll")]
        private static extern bool ReleaseCapture();

        [DllImport("user32.dll")]
        private static extern IntPtr SendMessage(IntPtr hWnd, int msg, int wParam, int lParam);

        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        private readonly WebView2 _web = new WebView2();
        private readonly Label _boot = new Label();
        private Icon _appIcon;
        private Process _engine;
        private bool _ready;
        private int _port = 8787;

        public ShellWindow()
        {
            Text = "larptweaks";
            FormBorderStyle = FormBorderStyle.None;
            BackColor = Color.FromArgb(7, 7, 8);
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(1380, 880);
            MinimumSize = new Size(1024, 700);
            KeyPreview = true;
            DoubleBuffered = true;

            ApplyThemeIcon();

            _web.Dock = DockStyle.Fill;
            _web.DefaultBackgroundColor = Color.FromArgb(7, 7, 8);
            Controls.Add(_web);

            _boot.AutoSize = false;
            _boot.Dock = DockStyle.Fill;
            _boot.TextAlign = ContentAlignment.MiddleCenter;
            _boot.ForeColor = Color.FromArgb(161, 161, 166);
            _boot.BackColor = Color.FromArgb(7, 7, 8);
            _boot.Font = new Font("Segoe UI", 10.5f);
            _boot.Text = "starting larptweaks…";
            Controls.Add(_boot);
            _boot.BringToFront();

            Load += async (s, e) => await Boot();
            FormClosing += OnClosing;
            Resize += (s, e) => ApplyCorners();
        }

        private void ApplyThemeIcon()
        {
            bool lightTaskbar = false;
            try
            {
                using (var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
                    @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                {
                    if (key != null)
                    {
                        object value = key.GetValue("SystemUsesLightTheme");
                        lightTaskbar = value != null && Convert.ToInt32(value) == 1;
                    }
                }
            }
            catch { }

            string resource = lightTaskbar ? "larptweaks-black.ico" : "larptweaks-white.ico";
            try
            {
                using (var stream = typeof(Program).Assembly.GetManifestResourceStream(resource))
                {
                    if (stream != null)
                    {
                        _appIcon = new Icon(stream);
                        Icon = _appIcon;
                    }
                }
            }
            catch { }
        }

        private void ApplyCorners()
        {
            try
            {
                int pref = 2; // DWMWCP_ROUND
                DwmSetWindowAttribute(Handle, 33, ref pref, sizeof(int));
            }
            catch { }
        }

        private async Task Boot()
        {
            ApplyCorners();
            MaximizedBounds = Screen.FromControl(this).WorkingArea;

            try
            {
                var env = await CoreWebView2Environment.CreateAsync(null, Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "larptweaks", "webview"));
                await _web.EnsureCoreWebView2Async(env);
            }
            catch (Exception ex)
            {
                _boot.Text = "WebView2 runtime missing.\r\nInstall the Microsoft Edge WebView2 Runtime, then reopen.\r\n\r\n" + ex.Message;
                return;
            }

            var core = _web.CoreWebView2;
            core.Settings.AreDefaultContextMenusEnabled = false;
            core.Settings.IsStatusBarEnabled = false;
            core.Settings.AreDevToolsEnabled = true;
            core.Settings.IsZoomControlEnabled = false;
            core.WebMessageReceived += OnWebMessage;
            core.NavigationCompleted += (s, e) => { _ready = true; };

            _boot.Text = "starting engine…";

            bool elevated = false;
            try { elevated = IsElevated(); } catch { }

            bool running = await Probe(_port);
            if (running)
            {
                bool admin = await ProbeAdmin(_port);
                if (!admin && elevated)
                {
                    await Quit(_port);
                    running = false;
                }
            }

            if (!running)
            {
                StartEngine();
                for (int i = 0; i < 80 && !await Probe(_port); i++)
                    await Task.Delay(250);
            }

            if (!await Probe(_port))
            {
                _boot.Text = "engine did not start.\r\nCheck data\\larptweaks.log, or run Larptweaks.cmd manually.";
                return;
            }

            _web.Visible = true;
            _web.BringToFront();
            core.Navigate("http://localhost:" + _port + "/?shell=1");
            await Task.Delay(1200);
            if (_boot.Visible) _boot.SendToBack();
        }

        private void StartEngine()
        {
            string root = AppDomain.CurrentDomain.BaseDirectory;
            string script = Path.Combine(root, "Larptweaks.ps1");
            if (!File.Exists(script))
            {
                // exe dropped next to the app folder
                string up = Path.GetFullPath(Path.Combine(root, "..", "Larptweaks.ps1"));
                if (File.Exists(up)) script = up;
            }
            if (!File.Exists(script))
            {
                _boot.Text = "Larptweaks.ps1 not found next to the shell.";
                return;
            }

            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + script + "\" -NoBrowser -Port " + _port
                    + (Environment.GetEnvironmentVariable("LARPTWEAKS_NO_ELEVATE") == "1" ? " -NoElevate" : ""),
                WorkingDirectory = Path.GetDirectoryName(script),
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardError = true,
                RedirectStandardOutput = true
            };

            try
            {
                _engine = Process.Start(psi);
                _engine.OutputDataReceived += (s, e) => { };
                _engine.ErrorDataReceived += (s, e) => { };
                _engine.BeginOutputReadLine();
                _engine.BeginErrorReadLine();
            }
            catch { }
        }

        private static async Task<bool> Probe(int port)
        {
            try
            {
                var req = (HttpWebRequest)WebRequest.Create("http://localhost:" + port + "/api/state");
                req.Timeout = 1500;
                req.Proxy = null;
                using (var res = (HttpWebResponse)await req.GetResponseAsync())
                    return res.StatusCode == HttpStatusCode.OK;
            }
            catch { return false; }
        }

        private static async Task<bool> ProbeAdmin(int port)
        {
            try
            {
                var req = (HttpWebRequest)WebRequest.Create("http://localhost:" + port + "/api/system");
                req.Timeout = 1500;
                req.Proxy = null;
                using (var res = (HttpWebResponse)await req.GetResponseAsync())
                using (var reader = new StreamReader(res.GetResponseStream()))
                {
                    string body = await reader.ReadToEndAsync();
                    return body.IndexOf("\"admin\":true", StringComparison.OrdinalIgnoreCase) >= 0
                        || body.IndexOf("\"admin\": true", StringComparison.OrdinalIgnoreCase) >= 0;
                }
            }
            catch { return false; }
        }

        private static async Task Quit(int port)
        {
            try
            {
                var req = (HttpWebRequest)WebRequest.Create("http://localhost:" + port + "/api/quit");
                req.Method = "POST";
                req.Timeout = 2000;
                req.Proxy = null;
                using (var res = (HttpWebResponse)await req.GetResponseAsync()) { }
                await Task.Delay(700);
            }
            catch { }
        }

        private static bool IsElevated()
        {
            using (var id = System.Security.Principal.WindowsIdentity.GetCurrent())
                return new System.Security.Principal.WindowsPrincipal(id)
                    .IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator);
        }

        private void OnWebMessage(object sender, CoreWebView2WebMessageReceivedEventArgs e)
        {
            string msg;
            try { msg = e.TryGetWebMessageAsString(); }
            catch { return; }
            if (string.IsNullOrEmpty(msg)) return;

            if (msg.StartsWith("resize:", StringComparison.Ordinal))
            {
                int code;
                switch (msg.Substring(7))
                {
                    case "left": code = 10; break;
                    case "right": code = 11; break;
                    case "top": code = 12; break;
                    case "topleft": code = 13; break;
                    case "topright": code = 14; break;
                    case "bottom": code = 15; break;
                    case "bottomleft": code = 16; break;
                    case "bottomright": code = 17; break;
                    default: return;
                }
                ReleaseCapture();
                SendMessage(Handle, WM_NCLBUTTONDOWN, code, 0);
                return;
            }

            switch (msg)
            {
                case "drag":
                    if (WindowState == FormWindowState.Maximized)
                    {
                        // restore under the cursor before dragging
                        var pos = PointToClient(Cursor.Position);
                        WindowState = FormWindowState.Normal;
                        Left = Cursor.Position.X - pos.X;
                        Top = Cursor.Position.Y - 12;
                    }
                    ReleaseCapture();
                    SendMessage(Handle, WM_NCLBUTTONDOWN, HTCAPTION, 0);
                    break;
                case "min":
                    WindowState = FormWindowState.Minimized;
                    break;
                case "max":
                    ToggleMax();
                    break;
                case "close":
                    Close();
                    break;
                case "state":
                    PostState();
                    break;
            }
        }

        private void ToggleMax()
        {
            if (WindowState == FormWindowState.Maximized) WindowState = FormWindowState.Normal;
            else
            {
                MaximizedBounds = Screen.FromControl(this).WorkingArea;
                WindowState = FormWindowState.Maximized;
            }
            PostState();
        }

        private void PostState()
        {
            try
            {
                if (_ready && _web.CoreWebView2 != null)
                    _web.CoreWebView2.PostWebMessageAsString(
                        "window:" + (WindowState == FormWindowState.Maximized ? "max" : "normal"));
            }
            catch { }
        }

        private void OnClosing(object sender, FormClosingEventArgs e)
        {
            try { Quit(_port).Wait(1200); } catch { }
            try { if (_engine != null && !_engine.HasExited) _engine.Kill(); } catch { }
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
        {
            if (keyData == (Keys.Alt | Keys.F4)) Close();
            if (keyData == Keys.F11) ToggleMax();
            if (keyData == (Keys.Control | Keys.R)) { try { _web.CoreWebView2.Reload(); } catch { } }
            if (keyData == Keys.F12) { try { _web.CoreWebView2.OpenDevToolsWindow(); } catch { } }
            return base.ProcessCmdKey(ref msg, keyData);
        }
    }
}
