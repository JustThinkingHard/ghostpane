// The tray app: waits for the Mac and shows its extra display.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Threading;
using System.Windows.Forms;

namespace Ghostpane
{
    sealed class TrayApp : ApplicationContext, IHost
    {
        const int PreferredPort = 47800;

        readonly NotifyIcon _tray;
        readonly ToolStripMenuItem _statusItem, _addressItem, _forgetItem;
        readonly Control _ui; // brings calls back to the interface thread
        readonly Store _store;
        readonly Server _server;
        readonly Advertiser _advertiser;
        Form _codeWindow;

        public TrayApp()
        {
            _ui = new Control();
            _ui.CreateControl();
            IntPtr handle = _ui.Handle; // forces its creation on this thread

            string folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Ghostpane");
            _store = new Store(folder,
                data => ProtectedData.Protect(data, null, DataProtectionScope.CurrentUser),
                data => ProtectedData.Unprotect(data, null, DataProtectionScope.CurrentUser));

            _statusItem = new ToolStripMenuItem { Enabled = false };
            _addressItem = new ToolStripMenuItem { Enabled = false };
            _forgetItem = new ToolStripMenuItem("Forget paired Macs...", null, (s, e) => Forget());
            var menu = new ContextMenuStrip();
            menu.Items.AddRange(new ToolStripItem[] { _statusItem, _addressItem, new ToolStripSeparator(), _forgetItem,
                new ToolStripMenuItem("Quit", null, (s, e) => ExitThread()) });
            menu.Opening += (s, e) =>
            {
                _addressItem.Text = "Address: " + Addresses();
                _forgetItem.Enabled = _store.Count > 0;
            };
            _tray = new NotifyIcon
            {
                Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath),
                ContextMenuStrip = menu,
                Visible = true,
            };
            SetStatus(null);

            _server = new Server(_store, this, PreferredPort);
            _advertiser = new Advertiser(_server.Port, _store.Id);
            if (_store.Count == 0)
                _tray.ShowBalloonTip(10000, "Ghostpane is ready", "Open Ghostpane on your Mac and choose " +
                    Environment.MachineName + " from its menu.", ToolTipIcon.Info);
        }

        protected override void ExitThreadCore()
        {
            _tray.Visible = false;
            _advertiser.Dispose();
            _server.Dispose();
            base.ExitThreadCore();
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
            return all.Length > 0 ? all : "no network";
        }

        void Forget()
        {
            if (MessageBox.Show("Forget every paired Mac? Each one will need a new code to connect.", "Ghostpane",
                    MessageBoxButtons.OKCancel, MessageBoxIcon.Question) == DialogResult.OK)
                _server.ForgetMacs();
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

    static class Program
    {
        [STAThread]
        static int Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if (args.Length == 2 && args[0] == "--self-test") return SelfTest.Run(args[1]);
            bool first;
            using (new Mutex(true, @"Local\Ghostpane", out first)) // one instance per user session
            {
                if (!first) return 0;
                Application.Run(new TrayApp());
            }
            return 0;
        }
    }
}
