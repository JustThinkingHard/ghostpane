// The tray app: waits for the Mac and shows its extra display.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace Ghostpane
{
    sealed class TrayApp : ApplicationContext, IHost
    {
        const int PreferredPort = 47800;

        readonly NotifyIcon _tray;
        readonly ToolStripMenuItem _statusItem;
        readonly Control _ui; // brings calls back to the interface thread
        readonly Store _store;
        readonly Server _server;
        readonly Advertiser _advertiser;
        Form _codeWindow;
        StatusWindow _window; // null while closed
        string _connectedMac;

        public TrayApp(bool showWindow, WaitHandle showRequested)
        {
            _ui = new Control();
            _ui.CreateControl();
            IntPtr handle = _ui.Handle; // forces its creation on this thread

            string folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Ghostpane");
            _store = new Store(folder,
                data => ProtectedData.Protect(data, null, DataProtectionScope.CurrentUser),
                data => ProtectedData.Unprotect(data, null, DataProtectionScope.CurrentUser));

            _statusItem = new ToolStripMenuItem { Enabled = false };
            var menu = new ContextMenuStrip();
            menu.Items.AddRange(new ToolStripItem[] { _statusItem, new ToolStripSeparator(),
                new ToolStripMenuItem("Open Ghostpane", null, (s, e) => ShowWindow()),
                new ToolStripMenuItem("Quit", null, (s, e) => ExitThread()) });
            _tray = new NotifyIcon
            {
                Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath),
                ContextMenuStrip = menu,
                Visible = true,
            };
            _tray.MouseClick += (s, e) => { if (e.Button == MouseButtons.Left) ShowWindow(); };
            SetStatus(null);

            _server = new Server(_store, this, PreferredPort);
            _advertiser = new Advertiser(_server.Port, _store.Id);
            Autostart.EnableOnFirstRun();
            // Set by another copy of the app, when the user opens it again.
            ThreadPool.RegisterWaitForSingleObject(showRequested, (o, timedOut) => OnUi(ShowWindow), null, Timeout.Infinite, false);
            if (showWindow) ShowWindow();
        }

        protected override void ExitThreadCore()
        {
            _tray.Visible = false;
            _advertiser.Dispose();
            _server.Dispose();
            base.ExitThreadCore();
        }

        void ShowWindow()
        {
            if (_window == null)
            {
                _window = new StatusWindow(GetState, _server.Forget, Autostart.Set);
                _window.FormClosed += (s, e) => _window = null; // a closed form disposes of itself
                _window.Show();
            }
            if (_window.WindowState == FormWindowState.Minimized) _window.WindowState = FormWindowState.Normal;
            _window.Activate();
        }

        AppState GetState()
        {
            string monitor;
            try
            {
                MonitorMode m = MainMonitor.Get();
                monitor = m.Width + " \u00D7 " + m.Height + " at " + m.MilliHertz / 1000 + " Hz";
            }
            catch (IOException) { monitor = "unknown"; }
            return new AppState
            {
                ConnectedMac = _connectedMac,
                Visible = _advertiser.Registered,
                Name = Environment.MachineName,
                Address = Addresses(),
                Monitor = monitor,
                Macs = _store.Macs(),
                StartsWithWindows = Autostart.ManagedByWindows ? (bool?)null : Autostart.Enabled,
            };
        }

        string Addresses()
        {
            IEnumerable<string> found = NetworkInterface.GetAllNetworkInterfaces()
                .Where(n => n.OperationalStatus == OperationalStatus.Up)
                .Select(n => n.GetIPProperties())
                .Where(p => p.GatewayAddresses.Any(g => g.Address.AddressFamily == AddressFamily.InterNetwork))
                .SelectMany(p => p.UnicastAddresses)
                .Where(a => a.Address.AddressFamily == AddressFamily.InterNetwork)
                .Select(a => a.Address + (_server.Port == PreferredPort ? "" : ":" + _server.Port));
            string all = string.Join(", ", found);
            return all.Length > 0 ? all : null;
        }

        void OnUi(Action action)
        {
            try { _ui.BeginInvoke(action); }
            catch (InvalidOperationException) { } // quitting
        }

        public MonitorMode GetMonitor() { return MainMonitor.Get(); }

        public IPlayer StartPlayer() { return new MpvPlayer(AppDomain.CurrentDomain.BaseDirectory); }

        public void SetStatus(string mac)
        {
            OnUi(() =>
            {
                _connectedMac = mac;
                if (_window != null) _window.UpdateState();
                string text = mac == null ? "Waiting for a Mac" : "Connected to " + mac;
                _statusItem.Text = text;
                text = "Ghostpane: " + text;
                _tray.Text = text.Length < 64 ? text : text.Substring(0, 63); // the most Windows accepts
            });
        }

        public void HideCode()
        {
            OnUi(() => { if (_codeWindow != null) _codeWindow.Close(); _codeWindow = null; });
        }

        public void ShowCode(string mac, string code)
        {
            OnUi(() =>
            {
                if (_codeWindow != null) _codeWindow.Close();
                _codeWindow = new CodeWindow(mac, code);
                _codeWindow.Show();
                _codeWindow.Activate();
            });
        }
    }

    sealed class CodeWindow : Form
    {
        public CodeWindow(string mac, string code)
        {
            Text = "Ghostpane";
            AutoScaleDimensions = new SizeF(96, 96);
            AutoScaleMode = AutoScaleMode.Dpi;
            ClientSize = new Size(420, 210);
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = MinimizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            TopMost = true;
            BackColor = Color.White;
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            Add("Type this code on " + mac, 11, FontStyle.Regular, 20, 30, Color.Black);
            Add(code.Substring(0, 3) + " " + code.Substring(3), 40, FontStyle.Bold, 60, 80, Color.FromArgb(60, 50, 160));
            Add("Not trying to connect a Mac? Close this window and ignore it.", 9, FontStyle.Regular, 160, 30, Color.DimGray);
        }

        void Add(string text, float size, FontStyle style, int top, int height, Color color)
        {
            Controls.Add(new Label
            {
                Text = text,
                Font = new Font("Segoe UI", size, style),
                ForeColor = color,
                Bounds = new Rectangle(10, top, 400, height),
                TextAlign = ContentAlignment.MiddleCenter,
                UseMnemonic = false,
                AutoEllipsis = true,
            });
        }
    }

    // Per user, so that changing it needs no administrator.
    static class Autostart
    {
        const string Run = @"Software\Microsoft\Windows\CurrentVersion\Run", Settings = @"Software\Ghostpane";

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        static extern int GetCurrentPackageFullName(ref int length, StringBuilder name);
        const int NoPackage = 15700;

        // The Store version declares its startup in its manifest, and Windows
        // Settings turns it on and off.
        public static readonly bool ManagedByWindows = InPackage();

        static bool InPackage()
        {
            int length = 0;
            return GetCurrentPackageFullName(ref length, null) != NoPackage;
        }

        public static bool Enabled
        {
            get { using (RegistryKey key = Registry.CurrentUser.OpenSubKey(Run)) return key != null && key.GetValue("Ghostpane") != null; }
        }

        public static void Set(bool on)
        {
            using (RegistryKey key = Registry.CurrentUser.CreateSubKey(Run))
            {
                if (on) key.SetValue("Ghostpane", "\"" + Application.ExecutablePath + "\" --background");
                else key.DeleteValue("Ghostpane", false);
            }
        }

        public static void EnableOnFirstRun()
        {
            if (ManagedByWindows) return;
            using (RegistryKey key = Registry.CurrentUser.CreateSubKey(Settings))
            {
                if (key.GetValue("Configured") != null) return;
                key.SetValue("Configured", 1);
            }
            Set(true);
        }
    }

    static class Program
    {
        [STAThread]
        static int Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if (args.Length == 2 && args[0] == "--self-test") return SelfTest.Run(args[1]);
            bool first;
            // One instance per user session: opening the app again shows the window of the first.
            using (var show = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\GhostpaneShow"))
            using (new Mutex(true, @"Local\Ghostpane", out first))
            {
                if (!first) { show.Set(); return 0; }
                Application.Run(new TrayApp(!args.Contains("--background"), show));
            }
            return 0;
        }
    }
}
