// larptweaks setup / uninstaller
// Build: csc /target:winexe /win32manifest:app.manifest /resource:payload.zip,payload.zip
//        /resource:logo.png,logo.png /resource:uninstall.exe,uninstall.exe Installer.cs

using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.IO;
using System.IO.Compression;
using System.Management;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace Larptweaks.Setup
{
    internal static class Program
    {
        [STAThread]
        private static void Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
#if UNINSTALLER_ONLY
            if (args.Length > 0 && args[0].Equals("/silent", StringComparison.OrdinalIgnoreCase))
            {
                Environment.ExitCode = SilentUninstall.Run();
                return;
            }
            Application.Run(new UninstallForm());
#else
            if (args.Length > 0 && args[0].Equals("/silent", StringComparison.OrdinalIgnoreCase))
            {
                Environment.ExitCode = SilentInstall.Run();
                return;
            }
            Application.Run(new SetupForm());
#endif
        }
    }

    internal static class Palette
    {
        public static readonly Color Bg = Color.FromArgb(7, 7, 8);
        public static readonly Color Field = Color.FromArgb(14, 14, 16);
        public static readonly Color FieldHover = Color.FromArgb(20, 20, 23);
        public static readonly Color Line = Color.FromArgb(32, 32, 36);
        public static readonly Color LineSoft = Color.FromArgb(24, 24, 27);
        public static readonly Color Ink = Color.FromArgb(245, 245, 245);
        public static readonly Color Muted = Color.FromArgb(150, 150, 158);
        public static readonly Color Dim = Color.FromArgb(98, 98, 106);
        public static readonly Color Danger = Color.FromArgb(255, 150, 140);

        public static readonly Font Wordmark = new Font("Segoe UI", 11.5f, FontStyle.Bold, GraphicsUnit.Point);
        public static readonly Font Title = new Font("Palatino Linotype", 25f, FontStyle.Regular, GraphicsUnit.Point);
        public static readonly Font Sub = new Font("Segoe UI", 10.5f, FontStyle.Regular, GraphicsUnit.Point);
        public static readonly Font Body = new Font("Segoe UI", 9.5f, FontStyle.Regular, GraphicsUnit.Point);
        public static readonly Font SmallCaps = new Font("Segoe UI", 8f, FontStyle.Bold, GraphicsUnit.Point);
        public static readonly Font Micro = new Font("Segoe UI", 8.5f, FontStyle.Regular, GraphicsUnit.Point);
        public static readonly Font Button = new Font("Segoe UI", 10f, FontStyle.Bold, GraphicsUnit.Point);
    }

    internal static class Gfx
    {
        public static GraphicsPath Round(Rectangle rect, int radius)
        {
            var path = new GraphicsPath();
            int d = radius * 2;
            if (d <= 0) { path.AddRectangle(rect); return path; }
            path.AddArc(rect.X, rect.Y, d, d, 180, 90);
            path.AddArc(rect.Right - d, rect.Y, d, d, 270, 90);
            path.AddArc(rect.Right - d, rect.Bottom - d, d, d, 0, 90);
            path.AddArc(rect.X, rect.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        public static void Hairline(Graphics g, int x1, int y1, int x2, int y2, Color color)
        {
            using (var pen = new Pen(color)) g.DrawLine(pen, x1, y1, x2, y2);
        }

        public static Image LoadResourceImage(string name)
        {
            try
            {
                using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
                {
                    if (stream == null) return null;
                    var buffer = new MemoryStream();
                    stream.CopyTo(buffer);
                    buffer.Position = 0;
                    return Image.FromStream(buffer);
                }
            }
            catch { return null; }
        }
    }

    internal sealed class PillButton : Button
    {
        public bool Primary = true;
        public bool Bare;
        private bool _hover;

        public PillButton()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                     ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            Cursor = Cursors.Hand;
            Font = Palette.Button;
            TabStop = true;
        }

        protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { _hover = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            using (var back = new SolidBrush(Palette.Bg)) g.FillRectangle(back, ClientRectangle);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            var rect = new Rectangle(0, 0, Width - 1, Height - 1);
            using (var path = Gfx.Round(rect, 10))
            {
                if (Primary)
                {
                    Color fill = Enabled
                        ? (_hover ? Color.FromArgb(224, 224, 226) : Color.FromArgb(245, 245, 245))
                        : Color.FromArgb(38, 38, 42);
                    using (var brush = new SolidBrush(fill)) g.FillPath(brush, path);
                }
                else if (!Bare)
                {
                    Color fill = Enabled
                        ? (_hover ? Palette.FieldHover : Palette.Field)
                        : Color.FromArgb(12, 12, 14);
                    using (var brush = new SolidBrush(fill)) g.FillPath(brush, path);
                    using (var pen = new Pen(Enabled ? Palette.Line : Palette.LineSoft)) g.DrawPath(pen, path);
                }
                else if (_hover)
                {
                    using (var brush = new SolidBrush(Palette.FieldHover)) g.FillPath(brush, path);
                }
            }
            Color ink;
            if (Primary) ink = Enabled ? Color.FromArgb(10, 10, 12) : Color.FromArgb(90, 90, 96);
            else if (Bare) ink = Enabled ? (_hover ? Palette.Ink : Palette.Muted) : Palette.Dim;
            else ink = Enabled ? Palette.Ink : Color.FromArgb(80, 80, 88);
            TextRenderer.DrawText(g, Text, Font, ClientRectangle, ink,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine);
        }
    }

    internal sealed class DarkCheck : CheckBox
    {
        private bool _hover;

        public DarkCheck()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                     ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            Font = Palette.Body;
            BackColor = Palette.Bg;
            Cursor = Cursors.Hand;
            Height = 22;
        }

        protected override void OnMouseEnter(EventArgs e) { _hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { _hover = false; Invalidate(); base.OnMouseLeave(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            using (var back = new SolidBrush(BackColor)) g.FillRectangle(back, ClientRectangle);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            var box = new Rectangle(0, (Height - 15) / 2, 15, 15);
            using (var path = Gfx.Round(box, 4))
            {
                if (Checked)
                {
                    using (var brush = new SolidBrush(Color.FromArgb(240, 240, 240))) g.FillPath(brush, path);
                    using (var pen = new Pen(Color.FromArgb(10, 10, 12), 1.6f))
                    {
                        g.DrawLines(pen, new Point[] {
                            new Point(box.X + 3, box.Y + 8),
                            new Point(box.X + 6, box.Y + 11),
                            new Point(box.X + 12, box.Y + 4)
                        });
                    }
                }
                else
                {
                    using (var brush = new SolidBrush(Color.FromArgb(12, 12, 14))) g.FillPath(brush, path);
                    using (var pen = new Pen(_hover ? Color.FromArgb(90, 90, 98) : Color.FromArgb(52, 52, 58))) g.DrawPath(pen, path);
                }
            }
            Color ink = Enabled ? Palette.Ink : Palette.Dim;
            TextRenderer.DrawText(g, Text, Font, new Point(25, (Height - Font.Height) / 2), ink,
                TextFormatFlags.Left | TextFormatFlags.NoPadding);
        }
    }

    internal sealed class Rail : Control
    {
        private double _value;

        public Rail()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                     ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            BackColor = Palette.Bg;
            Height = 4;
        }

        public double Value
        {
            get { return _value; }
            set
            {
                _value = Math.Max(0, Math.Min(1, value));
                Invalidate();
            }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            using (var back = new SolidBrush(Palette.Bg)) g.FillRectangle(back, ClientRectangle);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            var rect = new Rectangle(0, 0, Width, Height);
            using (var path = Gfx.Round(rect, Height / 2))
            using (var brush = new SolidBrush(Color.FromArgb(24, 24, 28)))
                g.FillPath(brush, path);

            int fill = (int)Math.Round(Width * _value);
            if (fill > 2)
            {
                var frect = new Rectangle(0, 0, fill, Height);
                using (var path = Gfx.Round(frect, Height / 2))
                using (var brush = new SolidBrush(Color.FromArgb(238, 238, 240)))
                    g.FillPath(brush, path);
            }
        }
    }

    internal sealed class Field : Panel
    {
        public TextBox Box;
        private bool _focus;

        public Field()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                     ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            BackColor = Palette.Bg;
            Height = 40;

            Box = new TextBox();
            Box.BorderStyle = BorderStyle.None;
            Box.BackColor = Palette.Field;
            Box.ForeColor = Palette.Ink;
            Box.Font = new Font("Segoe UI", 10f, FontStyle.Regular, GraphicsUnit.Point);
            Box.Location = new Point(13, 11);
            Box.Width = Width - 26;
            Box.Anchor = AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Top;
            Box.GotFocus += delegate { _focus = true; Invalidate(); };
            Box.LostFocus += delegate { _focus = false; Invalidate(); };
            Controls.Add(Box);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            using (var back = new SolidBrush(Palette.Bg)) g.FillRectangle(back, ClientRectangle);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            var rect = new Rectangle(0, 0, Width - 1, Height - 1);
            using (var path = Gfx.Round(rect, 9))
            {
                using (var brush = new SolidBrush(Palette.Field)) g.FillPath(brush, path);
                using (var pen = new Pen(_focus ? Color.FromArgb(120, 120, 128) : Palette.Line))
                    g.DrawPath(pen, path);
            }
        }
    }

    internal static class Shell
    {
        public const string UninstallKey = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\larptweaks";
        public const string Product = "larptweaks";
        public const string Version = "1.0.2";

        public static string DefaultDir()
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "larptweaks");
        }

        public static string StartMenuLink()
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonStartMenu),
                "Programs", "larptweaks.lnk");
        }

        public static string DesktopLink()
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory),
                "larptweaks.lnk");
        }

        public static void StopRunning()
        {
            foreach (string name in new string[] { "Larptweaks", "Larptweaks.dev" })
            {
                try
                {
                    foreach (var p in Process.GetProcessesByName(name))
                    {
                        try { p.Kill(); p.WaitForExit(3000); } catch { }
                    }
                }
                catch { }
            }

            try
            {
                using (var searcher = new ManagementObjectSearcher(
                    "SELECT ProcessId, CommandLine FROM Win32_Process WHERE Name = 'powershell.exe'"))
                {
                    foreach (ManagementObject item in searcher.Get())
                    {
                        try
                        {
                            string cmd = Convert.ToString(item["CommandLine"]);
                            if (cmd != null && cmd.IndexOf("Larptweaks.ps1", StringComparison.OrdinalIgnoreCase) >= 0)
                            {
                                int pid = Convert.ToInt32(item["ProcessId"]);
                                try { Process.GetProcessById(pid).Kill(); } catch { }
                            }
                        }
                        finally { item.Dispose(); }
                    }
                }
            }
            catch { }

            Thread.Sleep(700);
        }

        public static void KillOtherSetups()
        {
            try
            {
                int self = Process.GetCurrentProcess().Id;
                foreach (var p in Process.GetProcessesByName("larptweaks-setup"))
                {
                    if (p.Id == self) continue;
                    try { p.Kill(); p.WaitForExit(2000); } catch { }
                }
            }
            catch { }
        }

        public static void WriteUninstaller(string dir)
        {
            using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("uninstall.exe"))
            {
                if (stream == null) throw new InvalidOperationException("uninstaller payload missing");
                using (var file = File.Create(Path.Combine(dir, "uninstall.exe"))) stream.CopyTo(file);
            }
        }

        public static void CreateShortcut(string link, string target, string workingDir)        {
            try
            {
                object shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
                object shortcut = shell.GetType().InvokeMember("CreateShortcut", BindingFlags.InvokeMethod,
                    null, shell, new object[] { link });
                Type st = shortcut.GetType();
                st.InvokeMember("TargetPath", BindingFlags.SetProperty, null, shortcut, new object[] { target });
                st.InvokeMember("WorkingDirectory", BindingFlags.SetProperty, null, shortcut, new object[] { workingDir });
                st.InvokeMember("IconLocation", BindingFlags.SetProperty, null, shortcut, new object[] { target + ",0" });
                st.InvokeMember("Description", BindingFlags.SetProperty, null, shortcut, new object[] { "larptweaks" });
                st.InvokeMember("Save", BindingFlags.InvokeMethod, null, shortcut, null);
                Marshal.ReleaseComObject(shortcut);
                Marshal.ReleaseComObject(shell);
            }
            catch { }
        }

        public static void RemoveShortcuts()
        {
            foreach (string link in new string[] { StartMenuLink(), DesktopLink() })
            {
                try { if (File.Exists(link)) File.Delete(link); } catch { }
            }
        }

        public static void RegisterUninstall(string dir)
        {
            using (var key = Registry.LocalMachine.CreateSubKey(UninstallKey))
            {
                if (key == null) return;
                string exe = Path.Combine(dir, "Larptweaks.exe");
                key.SetValue("DisplayName", "larptweaks");
                key.SetValue("DisplayVersion", Version);
                key.SetValue("Publisher", "larptweaks");
                key.SetValue("InstallLocation", dir);
                key.SetValue("DisplayIcon", exe + ",0");
                key.SetValue("UninstallString", "\"" + Path.Combine(dir, "uninstall.exe") + "\"");
                key.SetValue("InstallDate", DateTime.Now.ToString("yyyyMMdd"));
                key.SetValue("NoModify", 1, RegistryValueKind.DWord);
                key.SetValue("NoRepair", 1, RegistryValueKind.DWord);
                key.SetValue("EstimatedSize", EstimateKb(dir), RegistryValueKind.DWord);
            }
        }

        public static void RemoveRegistration()
        {
            try { Registry.LocalMachine.DeleteSubKeyTree(UninstallKey, false); } catch { }
        }

        public static int EstimateKb(string dir)
        {
            long bytes = 0;
            try
            {
                foreach (var file in Directory.GetFiles(dir, "*", SearchOption.AllDirectories))
                {
                    try { bytes += new FileInfo(file).Length; } catch { }
                }
            }
            catch { }
            return (int)Math.Max(1, bytes / 1024);
        }

        public static string ArchiveData(string dir)
        {
            string data = Path.Combine(dir, "data");
            if (!Directory.Exists(data)) return null;
            string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "larptweaks");
            string archive = Path.Combine(root, "archive-" + DateTime.Now.ToString("yyyyMMdd-HHmmss"));
            bool copied = false;
            try
            {
                string backups = Path.Combine(data, "backups");
                if (Directory.Exists(backups))
                {
                    CopyTree(backups, Path.Combine(archive, "backups"));
                    copied = true;
                }
                foreach (string name in new string[] { "state.json", "larptweaks.log" })
                {
                    string src = Path.Combine(data, name);
                    if (File.Exists(src))
                    {
                        Directory.CreateDirectory(archive);
                        File.Copy(src, Path.Combine(archive, name), true);
                        copied = true;
                    }
                }
            }
            catch { }
            return copied ? archive : null;
        }

        private static void CopyTree(string from, string to)
        {
            Directory.CreateDirectory(to);
            foreach (string file in Directory.GetFiles(from))
                File.Copy(file, Path.Combine(to, Path.GetFileName(file)), true);
            foreach (string child in Directory.GetDirectories(from))
                CopyTree(child, Path.Combine(to, Path.GetFileName(child)));
        }

        public static string MoveSelfToTemp()
        {
            try
            {
                string temp = Path.Combine(Path.GetTempPath(),
                    "larptweaks-uninstall-" + Process.GetCurrentProcess().Id + ".exe");
                File.Move(Application.ExecutablePath, temp);
                return temp;
            }
            catch { return null; }
        }

        public static void ScheduleSelfDelete(string exePath)
        {
            if (string.IsNullOrEmpty(exePath)) return;
            try
            {
                var psi = new ProcessStartInfo("cmd.exe",
                    "/c ping -n 4 127.0.0.1 >nul & del /f /q \"" + exePath + "\"");
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                Process.Start(psi);
            }
            catch { }
        }

        public static void DeleteDirectory(string dir)
        {
            try
            {
                foreach (string file in Directory.GetFiles(dir, "*", SearchOption.AllDirectories))
                {
                    try { File.SetAttributes(file, FileAttributes.Normal); } catch { }
                    try { File.Delete(file); } catch { }
                }
            }
            catch { }
            try { Directory.Delete(dir, true); } catch { }
        }

        public static void OpenApp(string dir)
        {
            try
            {
                var psi = new ProcessStartInfo(Path.Combine(dir, "Larptweaks.exe"));
                psi.WorkingDirectory = dir;
                psi.UseShellExecute = true;
                Process.Start(psi);
            }
            catch { }
        }
    }

    internal static class Payload
    {
        public static void Extract(string dir, Action<int, string> report)
        {
            string temp = Path.Combine(Path.GetTempPath(),
                "larptweaks-payload-" + Process.GetCurrentProcess().Id + ".zip");
            try
            {
                using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("payload.zip"))
                {
                    if (stream == null) throw new InvalidOperationException("setup payload missing");
                    using (var file = File.Create(temp)) stream.CopyTo(file);
                }

                using (var zip = ZipFile.OpenRead(temp))
                {
                    int total = Math.Max(1, zip.Entries.Count);
                    int index = 0;
                    int last = -10;
                    string root = Path.GetFullPath(dir) + Path.DirectorySeparatorChar;
                    foreach (var entry in zip.Entries)
                    {
                        string dest = Path.GetFullPath(Path.Combine(dir, entry.FullName.Replace('/', '\\')));
                        if (!dest.StartsWith(root, StringComparison.OrdinalIgnoreCase)) continue;

                        if (string.IsNullOrEmpty(entry.Name))
                        {
                            Directory.CreateDirectory(dest);
                        }
                        else
                        {
                            Directory.CreateDirectory(Path.GetDirectoryName(dest));
                            entry.ExtractToFile(dest, true);
                        }

                        index++;
                        int percent = 5 + (int)(81.0 * index / total);
                        if (percent - last >= 2 || index == total)
                        {
                            last = percent;
                            report(percent, "Installing larptweaks...");
                        }
                    }
                }

                // 1.0.0 shipped the UI flat next to the engine; drop those copies
                if (File.Exists(Path.Combine(dir, "ui", "index.html")))
                {
                    foreach (var stale in new[] { "index.html", "logo.png", "logo-sm.png", "wallpaper-preview.jpg" })
                    {
                        try
                        {
                            string path = Path.Combine(dir, stale);
                            if (File.Exists(path)) File.Delete(path);
                        }
                        catch { }
                    }
                }
            }
            finally
            {
                try { if (File.Exists(temp)) File.Delete(temp); } catch { }
            }
        }
    }

#if !UNINSTALLER_ONLY
    internal static class SilentInstall
    {
        public static int Run()
        {
            try
            {
                string dir = Shell.DefaultDir();
                Shell.KillOtherSetups();
                Shell.StopRunning();
                Directory.CreateDirectory(dir);
                Payload.Extract(dir, delegate(int percent, string status) { });
                Shell.WriteUninstaller(dir);
                Shell.CreateShortcut(Shell.StartMenuLink(), Path.Combine(dir, "Larptweaks.exe"), dir);
                Shell.RegisterUninstall(dir);
                return 0;
            }
            catch (Exception ex)
            {
                try
                {
                    File.WriteAllText(Path.Combine(Path.GetTempPath(), "larptweaks-silent-install.log"),
                        ex.ToString());
                }
                catch { }
                return 1;
            }
        }
    }

    internal sealed class SetupForm : Form
    {
        private const int W = 760;
        private const int H = 520;

        [DllImport("user32.dll")]
        private static extern bool ReleaseCapture();

        [DllImport("user32.dll")]
        private static extern IntPtr SendMessage(IntPtr hWnd, int msg, int wParam, int lParam);

        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        private readonly Image _logo;
        private readonly Field _path;
        private readonly PillButton _browse;
        private readonly DarkCheck _desktop;
        private readonly DarkCheck _launch;
        private readonly PillButton _install;
        private readonly PillButton _cancel;
        private readonly PillButton _open;
        private readonly PillButton _close;
        private readonly PillButton _x;
        private readonly Rail _rail;
        private readonly Label _status;
        private readonly BackgroundWorker _worker;
        private string _state = "ready";
        private string _statusText = "";
        private string _error = "";
        private string _installedDir = "";

        public SetupForm()
        {
            Text = "larptweaks setup";
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(W, H);
            BackColor = Palette.Bg;
            DoubleBuffered = true;
            KeyPreview = true;
            Font = Palette.Body;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            _logo = Gfx.LoadResourceImage("logo.png");

            _path = new Field();
            _path.SetBounds(36, 216, 560, 40);
            _path.Box.Text = Shell.DefaultDir();
            _path.Box.SelectionStart = _path.Box.Text.Length;
            _path.Box.SelectionLength = 0;

            _browse = new PillButton();
            _browse.Primary = false;
            _browse.Text = "Browse";
            _browse.SetBounds(608, 216, 116, 40);
            _browse.Click += OnBrowse;

            _desktop = new DarkCheck();
            _desktop.Text = "Desktop shortcut";
            _desktop.Checked = true;
            _desktop.SetBounds(36, 284, 260, 22);

            _launch = new DarkCheck();
            _launch.Text = "Open larptweaks when done";
            _launch.Checked = true;
            _launch.SetBounds(36, 312, 300, 22);

            _install = new PillButton();
            _install.Primary = true;
            _install.Text = "Install";
            _install.SetBounds(36, 372, 196, 46);
            _install.Click += OnInstall;

            _cancel = new PillButton();
            _cancel.Primary = false;
            _cancel.Text = "Not now";
            _cancel.SetBounds(244, 372, 116, 46);
            _cancel.Click += delegate { Close(); };

            _open = new PillButton();
            _open.Primary = true;
            _open.Text = "Open larptweaks";
            _open.SetBounds(36, 372, 196, 46);
            _open.Click += delegate { Shell.OpenApp(_installedDir); Close(); };

            _close = new PillButton();
            _close.Primary = false;
            _close.Text = "Close";
            _close.SetBounds(244, 372, 116, 46);
            _close.Click += delegate { Close(); };

            _x = new PillButton();
            _x.Primary = false;
            _x.Font = new Font("Segoe UI", 9f, FontStyle.Regular, GraphicsUnit.Point);
            _x.Text = "×";
            _x.Bare = true;
            _x.SetBounds(W - 52, 16, 28, 28);
            _x.Click += delegate { Close(); };

            _rail = new Rail();
            _rail.SetBounds(36, 402, 688, 4);
            _rail.Value = 0;

            _status = new Label();
            _status.AutoSize = false;
            _status.BackColor = Palette.Bg;
            _status.ForeColor = Palette.Muted;
            _status.Font = Palette.Micro;
            _status.SetBounds(36, 418, 688, 22);
            _status.TextAlign = ContentAlignment.MiddleLeft;

            Controls.AddRange(new Control[] {
                _path, _browse, _desktop, _launch, _install, _cancel, _open, _close, _x, _rail, _status
            });

            _worker = new BackgroundWorker();
            _worker.WorkerReportsProgress = true;
            _worker.DoWork += OnWork;
            _worker.ProgressChanged += OnProgress;
            _worker.RunWorkerCompleted += OnDone;

            MouseDown += OnDrag;
            KeyDown += delegate(object s, KeyEventArgs e)
            {
                if (e.KeyCode == Keys.Escape && _state != "busy") Close();
                if (e.KeyCode == Keys.Enter && _state == "ready") OnInstall(null, null);
            };

            ApplyState();
            Shown += delegate { _install.Focus(); };
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            try
            {
                int pref = 2;
                DwmSetWindowAttribute(Handle, 33, ref pref, sizeof(int));
            }
            catch { }
        }

        private void OnDrag(object sender, MouseEventArgs e)
        {
            if (e.Button == MouseButtons.Left)
            {
                ReleaseCapture();
                SendMessage(Handle, 0xA1, 0x2, 0);
            }
        }

        private void OnBrowse(object sender, EventArgs e)
        {
            using (var dialog = new FolderBrowserDialog())
            {
                dialog.Description = "Where should larptweaks live?";
                dialog.SelectedPath = Directory.Exists(_path.Box.Text) ? _path.Box.Text : Shell.DefaultDir();
                dialog.ShowNewFolderButton = true;
                if (dialog.ShowDialog(this) == DialogResult.OK)
                    _path.Box.Text = dialog.SelectedPath;
            }
        }

        private void ApplyState()
        {
            bool ready = _state == "ready";
            bool busy = _state == "busy";
            bool done = _state == "done";

            _path.Visible = ready;
            _browse.Visible = ready;
            _desktop.Visible = ready;
            _launch.Visible = ready;
            _install.Visible = ready;
            _cancel.Visible = ready;
            _open.Visible = done;
            _close.Visible = done || _state == "error";
            if (_state == "error") _close.SetBounds(36, 372, 116, 46);
            else _close.SetBounds(244, 372, 116, 46);
            _rail.Visible = busy;
            _status.Visible = busy;
            _x.Enabled = !busy;
            _x.Visible = !done;
            Invalidate();
        }

        private void OnInstall(object sender, EventArgs e)
        {
            string dir = _path.Box.Text.Trim();
            if (dir.Length == 0 || dir.IndexOfAny(Path.GetInvalidPathChars()) >= 0)
            {
                _state = "error";
                _error = "That install path is not valid. Pick a folder and try again.";
                ApplyState();
                return;
            }
            try { dir = Path.GetFullPath(dir); }
            catch
            {
                _state = "error";
                _error = "That install path is not valid. Pick a folder and try again.";
                ApplyState();
                return;
            }

            _installedDir = dir;
            _state = "busy";
            _statusText = "Preparing...";
            _rail.Value = 0;
            ApplyState();
            _worker.RunWorkerAsync(new object[] { dir, _desktop.Checked, _launch.Checked });
        }

        private void OnWork(object sender, DoWorkEventArgs e)
        {
            var args = (object[])e.Argument;
            string dir = (string)args[0];
            var worker = (BackgroundWorker)sender;

            worker.ReportProgress(2, "Closing running instances...");
            Shell.StopRunning();

            worker.ReportProgress(5, "Installing larptweaks...");
            Directory.CreateDirectory(dir);
            ExtractPayload(dir, worker);

            worker.ReportProgress(86, "Adding the uninstaller...");
            WriteUninstaller(dir);

            worker.ReportProgress(90, "Creating shortcuts...");
            Shell.CreateShortcut(Shell.StartMenuLink(), Path.Combine(dir, "Larptweaks.exe"), dir);
            if ((bool)args[1])
                Shell.CreateShortcut(Shell.DesktopLink(), Path.Combine(dir, "Larptweaks.exe"), dir);

            worker.ReportProgress(96, "Registering larptweaks...");
            Shell.RegisterUninstall(dir);

            worker.ReportProgress(100, "Done.");
            e.Result = args;
        }

        private void ExtractPayload(string dir, BackgroundWorker worker)
        {
            Payload.Extract(dir, delegate(int percent, string status)
            {
                worker.ReportProgress(percent, status);
            });
        }

        private void WriteUninstaller(string dir)
        {
            Shell.WriteUninstaller(dir);
        }

        private void OnProgress(object sender, ProgressChangedEventArgs e)
        {
            _rail.Value = e.ProgressPercentage / 100.0;
            _statusText = Convert.ToString(e.UserState);
            _status.Text = _statusText;
            Invalidate();
        }

        private void OnDone(object sender, RunWorkerCompletedEventArgs e)
        {
            if (e.Error != null)
            {
                _state = "error";
                _error = e.Error.Message;
                ApplyState();
                return;
            }
            _state = "done";
            ApplyState();
            if ((bool)((object[])e.Result)[2])
                Shell.OpenApp(_installedDir);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
            using (var brush = new SolidBrush(Palette.Bg)) g.FillRectangle(brush, ClientRectangle);

            using (var glow = new LinearGradientBrush(new Rectangle(0, 0, W, 280),
                Color.FromArgb(13, 255, 255, 255), Color.FromArgb(0, 255, 255, 255), 62f))
            {
                g.FillRectangle(glow, new Rectangle(0, 0, W, 280));
            }

            if (_logo != null)
            {
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.DrawImage(_logo, new Rectangle(36, 18, 28, 28));
            }
            TextRenderer.DrawText(g, "larptweaks", Palette.Wordmark, new Point(72, 23), Palette.Ink);
            TextRenderer.DrawText(g, "setup", Palette.Micro, new Point(166, 27), Palette.Dim);
            TextRenderer.DrawText(g, "v" + Shell.Version, Palette.Micro, new Point(W - 92, 27), Palette.Dim);
            Gfx.Hairline(g, 0, 64, W, 64, Palette.LineSoft);

            string title;
            string sub;
            Color subColor = Palette.Muted;
            if (_state == "busy")
            {
                title = "Installing larptweaks.";
                sub = "A few seconds. Do not close this window.";
            }
            else if (_state == "done")
            {
                title = "You're set.";
                sub = "larptweaks is installed. It asks for admin each time it opens.";
            }
            else if (_state == "error")
            {
                title = "Install did not finish.";
                sub = _error;
                subColor = Palette.Danger;
            }
            else
            {
                title = "Install larptweaks.";
                sub = "1,442 tweaks. 13 wallpapers. Full rollback. Nothing leaves this machine.";
            }

            g.DrawString(title, Palette.Title, new SolidBrush(Palette.Ink), 34f, 92f);
            var subRect = new RectangleF(36f, 144f, W - 72f, 46f);
            g.DrawString(sub, Palette.Sub, new SolidBrush(subColor), subRect);

            if (_state == "ready")
            {
                TextRenderer.DrawText(g, "INSTALL LOCATION", Palette.SmallCaps, new Point(36, 196), Palette.Dim,
                    TextFormatFlags.NoPadding);
                TextRenderer.DrawText(g, "Everything stays local. Registry snapshots make every toggle reversible.",
                    Palette.SmallCaps, new Point(36, 344), Palette.Dim, TextFormatFlags.NoPadding);
            }

            if (_state == "busy")
            {
                string status = _statusText;
                TextRenderer.DrawText(g, status, Palette.Micro, new Point(36, 418), Palette.Muted,
                    TextFormatFlags.NoPadding);
                string percent = ((int)Math.Round(_rail.Value * 100)) + "%";
                var size = TextRenderer.MeasureText(percent, Palette.Micro);
                TextRenderer.DrawText(g, percent, Palette.Micro, new Point(W - 36 - size.Width, 418),
                    Palette.Dim, TextFormatFlags.NoPadding);
            }

            if (_state == "done")
            {
                var tick = new Rectangle(36, 200, 22, 22);
                using (var pen = new Pen(Color.FromArgb(232, 232, 234), 1.6f))
                {
                    g.DrawEllipse(pen, tick);
                    g.DrawLines(pen, new Point[] {
                        new Point(41, 211), new Point(45, 215), new Point(53, 206)
                    });
                }
                TextRenderer.DrawText(g, "Uninstall any time from Settings > Apps > larptweaks.",
                    Palette.Body, new Point(70, 203), Palette.Muted);
            }

            Gfx.Hairline(g, 0, 478, W, 478, Palette.LineSoft);
            TextRenderer.DrawText(g, "Windows 10 / 11  ·  WebView2 Runtime  ·  Administrator",
                Palette.Micro, new Point(36, 490), Palette.Dim, TextFormatFlags.NoPadding);
            TextRenderer.DrawText(g, "larptweaks", Palette.Micro, new Point(W - 100, 490), Palette.Dim,
                TextFormatFlags.NoPadding);
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (_state == "busy" && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                return;
            }
            base.OnFormClosing(e);
        }
    }
#else
    internal static class SilentUninstall
    {
        public static int Run()
        {
            try
            {
                string dir = Path.GetDirectoryName(Application.ExecutablePath);
                Shell.StopRunning();
                Shell.RemoveShortcuts();
                Shell.RemoveRegistration();
                Shell.ArchiveData(dir);
                string temp = Shell.MoveSelfToTemp();
                Shell.DeleteDirectory(dir);
                Shell.ScheduleSelfDelete(temp);
                return 0;
            }
            catch (Exception ex)
            {
                try
                {
                    File.WriteAllText(Path.Combine(Path.GetTempPath(), "larptweaks-silent-uninstall.log"),
                        ex.ToString());
                }
                catch { }
                return 1;
            }
        }
    }

    internal sealed class UninstallForm : Form
    {
        private const int W = 760;
        private const int H = 520;

        [DllImport("user32.dll")]
        private static extern bool ReleaseCapture();

        [DllImport("user32.dll")]
        private static extern IntPtr SendMessage(IntPtr hWnd, int msg, int wParam, int lParam);

        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        private readonly Image _logo;
        private readonly PillButton _remove;
        private readonly PillButton _keep;
        private readonly PillButton _x;
        private readonly Rail _rail;
        private readonly Label _status;
        private readonly BackgroundWorker _worker;
        private string _state = "ready";
        private string _statusText = "";
        private string _error = "";

        public UninstallForm()
        {
            Text = "larptweaks uninstall";
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(W, H);
            BackColor = Palette.Bg;
            DoubleBuffered = true;
            Font = Palette.Body;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            _logo = Gfx.LoadResourceImage("logo.png");

            _remove = new PillButton();
            _remove.Primary = true;
            _remove.Text = "Remove";
            _remove.SetBounds(36, 372, 196, 46);
            _remove.Click += OnRemove;

            _keep = new PillButton();
            _keep.Primary = false;
            _keep.Text = "Keep it";
            _keep.SetBounds(244, 372, 116, 46);
            _keep.Click += delegate { Close(); };

            _x = new PillButton();
            _x.Primary = false;
            _x.Font = new Font("Segoe UI", 9f, FontStyle.Regular, GraphicsUnit.Point);
            _x.Text = "×";
            _x.Bare = true;
            _x.SetBounds(W - 52, 16, 28, 28);
            _x.Click += delegate { Close(); };

            _rail = new Rail();
            _rail.SetBounds(36, 402, 688, 4);

            _status = new Label();
            _status.AutoSize = false;
            _status.BackColor = Palette.Bg;
            _status.ForeColor = Palette.Muted;
            _status.Font = Palette.Micro;
            _status.SetBounds(36, 418, 688, 22);

            Controls.AddRange(new Control[] { _remove, _keep, _x, _rail, _status });

            _worker = new BackgroundWorker();
            _worker.WorkerReportsProgress = true;
            _worker.DoWork += OnWork;
            _worker.ProgressChanged += OnProgress;
            _worker.RunWorkerCompleted += OnDone;

            MouseDown += OnDrag;
            ApplyState();
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            try
            {
                int pref = 2;
                DwmSetWindowAttribute(Handle, 33, ref pref, sizeof(int));
            }
            catch { }
        }

        private void OnDrag(object sender, MouseEventArgs e)
        {
            if (e.Button == MouseButtons.Left) { ReleaseCapture(); SendMessage(Handle, 0xA1, 0x2, 0); }
        }

        private void ApplyState()
        {
            bool ready = _state == "ready";
            bool busy = _state == "busy";
            _remove.Visible = ready;
            _keep.Visible = ready;
            _x.Enabled = !busy;
            _rail.Visible = busy;
            _status.Visible = busy;
            Invalidate();
        }

        private void OnRemove(object sender, EventArgs e)
        {
            _state = "busy";
            _statusText = "Stopping larptweaks...";
            ApplyState();
            _worker.RunWorkerAsync();
        }

        private void OnWork(object sender, DoWorkEventArgs e)
        {
            var worker = (BackgroundWorker)sender;
            string dir = Path.GetDirectoryName(Application.ExecutablePath);

            worker.ReportProgress(10, "Closing running instances...");
            Shell.StopRunning();

            worker.ReportProgress(28, "Removing shortcuts...");
            Shell.RemoveShortcuts();

            worker.ReportProgress(42, "Unregistering larptweaks...");
            Shell.RemoveRegistration();

            worker.ReportProgress(58, "Archiving registry snapshots...");
            Shell.ArchiveData(dir);

            worker.ReportProgress(72, "Removing files...");
            string temp = Shell.MoveSelfToTemp();
            Shell.DeleteDirectory(dir);

            worker.ReportProgress(100, "Removed.");
            e.Result = temp;
        }

        private void OnProgress(object sender, ProgressChangedEventArgs e)
        {
            _rail.Value = e.ProgressPercentage / 100.0;
            _statusText = Convert.ToString(e.UserState);
            _status.Text = _statusText;
            Invalidate();
        }

        private void OnDone(object sender, RunWorkerCompletedEventArgs e)
        {
            if (e.Error != null)
            {
                _state = "error";
                _error = e.Error.Message;
                ApplyState();
                return;
            }
            Shell.ScheduleSelfDelete(Convert.ToString(e.Result));
            Close();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
            using (var brush = new SolidBrush(Palette.Bg)) g.FillRectangle(brush, ClientRectangle);
            using (var glow = new LinearGradientBrush(new Rectangle(0, 0, W, 280),
                Color.FromArgb(12, 255, 255, 255), Color.FromArgb(0, 255, 255, 255), 62f))
                g.FillRectangle(glow, new Rectangle(0, 0, W, 280));

            if (_logo != null)
            {
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.DrawImage(_logo, new Rectangle(36, 18, 28, 28));
            }
            TextRenderer.DrawText(g, "larptweaks", Palette.Wordmark, new Point(72, 23), Palette.Ink);
            TextRenderer.DrawText(g, "uninstall", Palette.Micro, new Point(166, 27), Palette.Dim);
            TextRenderer.DrawText(g, "v" + Shell.Version, Palette.Micro, new Point(W - 92, 27), Palette.Dim);
            Gfx.Hairline(g, 0, 64, W, 64, Palette.LineSoft);

            string title = _state == "busy" ? "Removing larptweaks." : "Remove larptweaks?";
            g.DrawString(title, Palette.Title, new SolidBrush(Palette.Ink), 34f, 92f);

            string sub = _state == "busy"
                ? "The app, shortcuts and catalog are being deleted."
                : "The app, its shortcuts and the tweak catalog are deleted from this PC.";
            g.DrawString(sub, Palette.Sub, new SolidBrush(Palette.Muted), new RectangleF(36f, 144f, W - 72f, 44f));

            if (_state == "ready")
            {
                string body =
                    "Tweaks you already applied stay applied. Registry snapshots and history are moved to\n" +
                    "%LOCALAPPDATA%\\larptweaks\\archive-<timestamp> before removal, so you can still roll\n" +
                    "changes back by hand.";
                g.DrawString(body, Palette.Body, new SolidBrush(Palette.Muted), new RectangleF(36f, 210f, W - 72f, 80f));

                TextRenderer.DrawText(g, "This cannot be undone from inside the app.",
                    Palette.SmallCaps, new Point(36, 336), Palette.Dim, TextFormatFlags.NoPadding);
            }

            if (_state == "error")
            {
                g.DrawString(_error, Palette.Body, new SolidBrush(Palette.Danger), new RectangleF(36f, 210f, W - 72f, 80f));
            }

            if (_state == "busy")
            {
                TextRenderer.DrawText(g, _statusText, Palette.Micro, new Point(36, 418), Palette.Muted,
                    TextFormatFlags.NoPadding);
                string percent = ((int)Math.Round(_rail.Value * 100)) + "%";
                var size = TextRenderer.MeasureText(percent, Palette.Micro);
                TextRenderer.DrawText(g, percent, Palette.Micro, new Point(W - 36 - size.Width, 418),
                    Palette.Dim, TextFormatFlags.NoPadding);
            }

            Gfx.Hairline(g, 0, 478, W, 478, Palette.LineSoft);
            TextRenderer.DrawText(g, "Windows 10 / 11  ·  WebView2 Runtime  ·  Administrator",
                Palette.Micro, new Point(36, 490), Palette.Dim, TextFormatFlags.NoPadding);
            TextRenderer.DrawText(g, "larptweaks", Palette.Micro, new Point(W - 100, 490), Palette.Dim,
                TextFormatFlags.NoPadding);
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (_state == "busy" && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                return;
            }
            base.OnFormClosing(e);
        }
    }
#endif
}




