// The app's window. Created when opened and freed when closed.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;

namespace Ghostpane
{
    public sealed class AppState
    {
        public string ConnectedMac;  // null when none
        public bool Visible;         // announced on the network
        public string Name, Address, Monitor; // Address is null without a network
        public List<KeyValuePair<string, string>> Macs; // id -> name
        public bool? StartsWithWindows; // null when only Windows Settings can change it
    }

    sealed class StatusWindow : Form
    {
        static readonly Color Good = Color.FromArgb(40, 160, 70), Warning = Color.FromArgb(220, 130, 0);

        readonly Func<AppState> _state;
        readonly Action<string> _forget;
        readonly Label _dot, _title, _detail, _name, _address, _monitor, _noMacs;
        readonly ListBox _macs;
        readonly Button _forgetButton;
        readonly Timer _timer;
        List<KeyValuePair<string, string>> _shown = new List<KeyValuePair<string, string>>();

        public StatusWindow(Func<AppState> state, Action<string> forget, Action<bool> setStart)
        {
            _state = state;
            _forget = forget;
            SuspendLayout();
            AutoScaleDimensions = new SizeF(96, 96);
            AutoScaleMode = AutoScaleMode.Dpi;
            Text = "Ghostpane";
            Font = new Font("Segoe UI", 9);
            BackColor = Color.White;
            ClientSize = new Size(420, 410);
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);

            _dot = Add("\u25CF", 20, 18, 26, 30, 15, Good);
            _title = Add("", 48, 18, 352, 28, 13, Color.Black, FontStyle.Bold);
            _detail = Add("", 48, 48, 352, 36, 9, Color.DimGray);
            Line(92);
            Add("This PC", 20, 104, 380, 20, 9, Color.DimGray, FontStyle.Bold);
            _name = Row("Name", 128);
            _address = Row("Address", 150);
            _monitor = Row("Monitor", 172);
            Line(204);
            Add("Paired Macs", 20, 216, 380, 20, 9, Color.DimGray, FontStyle.Bold);
            _macs = new ListBox { Bounds = new Rectangle(20, 240, 280, 94), IntegralHeight = false, AccessibleName = "Paired Macs" };
            _macs.SelectedIndexChanged += (s, e) => _forgetButton.Enabled = _macs.SelectedIndex >= 0;
            _forgetButton = new Button { Text = "Forget", Bounds = new Rectangle(310, 239, 90, 28), Enabled = false };
            _forgetButton.Click += (s, e) => ForgetSelected();
            _noMacs = Add("", 20, 240, 380, 40, 9, Color.Black);
            Line(348);
            Controls.AddRange(new Control[] { _macs, _forgetButton, StartOption(state().StartsWithWindows, setStart) });
            ResumeLayout(false);

            UpdateState();
            // The address and visibility change with the network.
            _timer = new Timer { Interval = 2000 };
            _timer.Tick += (s, e) => UpdateState();
            _timer.Start();
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) _timer.Dispose();
            base.Dispose(disposing);
        }

        public void UpdateState()
        {
            AppState s = _state();
            if (s.ConnectedMac != null)
                Header(Good, "Connected to " + s.ConnectedMac, "Press q or Esc in the video to close it.");
            else if (s.Address == null)
                Header(Warning, "No network", "Connect this PC to the same network as your Mac.");
            else if (!s.Visible)
                Header(Warning, "Listening, but not visible",
                    "Macs cannot find this PC by themselves. On the Mac, choose Connect by Address and type the address below.");
            else
                Header(Good, "Ready for your Mac", "Listening. Macs on this network can see this PC.");
            Set(_name, s.Name);
            Set(_address, s.Address ?? "none");
            Set(_monitor, s.Monitor);

            if (!s.Macs.SequenceEqual(_shown))
            {
                _shown = s.Macs;
                _macs.Items.Clear();
                foreach (var mac in s.Macs) _macs.Items.Add(mac.Value);
                _forgetButton.Enabled = false;
            }
            Set(_noMacs, "None yet. Open Ghostpane on your Mac and choose " + s.Name + ".");
            _noMacs.Visible = s.Macs.Count == 0;
            _macs.Visible = _forgetButton.Visible = s.Macs.Count > 0;
        }

        static Control StartOption(bool? starts, Action<bool> setStart)
        {
            var bounds = new Rectangle(20, 364, 380, 24);
            if (starts == null)
            {
                var link = new LinkLabel { Text = "Choose whether Ghostpane starts with Windows...", Bounds = bounds };
                link.LinkClicked += (s, e) => Process.Start("ms-settings:startupapps");
                return link;
            }
            var box = new CheckBox { Text = "Start with Windows", Bounds = bounds, Checked = starts.Value };
            box.CheckedChanged += (s, e) => setStart(box.Checked);
            return box;
        }

        void Header(Color color, string title, string detail)
        {
            _dot.ForeColor = color;
            Set(_title, title);
            Set(_detail, detail);
        }

        static void Set(Label label, string text) { if (label.Text != text) label.Text = text; }

        void ForgetSelected()
        {
            int i = _macs.SelectedIndex;
            if (i < 0) return;
            KeyValuePair<string, string> mac = _shown[i]; // the list may change while the question is open
            if (MessageBox.Show(this, "Forget " + mac.Value + "? It will need a new code to connect.", "Ghostpane",
                    MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return;
            _forget(mac.Key);
            UpdateState();
        }

        Label Row(string title, int top)
        {
            Add(title, 20, top, 80, 20, 9, Color.DimGray);
            return Add("", 100, top, 300, 20, 9, Color.Black);
        }

        void Line(int top)
        {
            Controls.Add(new Label { Bounds = new Rectangle(20, top, 380, 1), BackColor = Color.Gainsboro });
        }

        Label Add(string text, int left, int top, int width, int height, float size, Color color, FontStyle style = FontStyle.Regular)
        {
            var label = new Label
            {
                Text = text,
                Bounds = new Rectangle(left, top, width, height),
                Font = new Font("Segoe UI", size, style),
                ForeColor = color,
                UseMnemonic = false,
                AutoEllipsis = true,
            };
            Controls.Add(label);
            return label;
        }
    }
}
