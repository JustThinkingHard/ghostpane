// Shows the video in mpv, full screen on the main monitor.
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;

namespace Ghostpane
{
    public sealed class MpvPlayer : IPlayer
    {
        readonly Process _mpv;
        readonly Stream _input;

        public MpvPlayer(string folder, string extraArguments = "")
        {
            string mpv = Path.Combine(folder, @"mpv\mpv.exe");
            var info = new ProcessStartInfo(mpv,
                // A live display is never rewound: keep no past video in memory.
                "--cache=no --demuxer-max-bytes=16MiB --demuxer-max-back-bytes=0 " +
                "--no-config --profile=low-latency --untimed --fs --hwdec=d3d11va --no-audio --no-osc --no-ytdl " +
                "--cursor-autohide=always --input-terminal=no --no-input-default-bindings " +
                "--input-conf=\"" + Path.Combine(folder, "mpv-input.conf") + "\" " +
                "--title=Ghostpane --demuxer-lavf-format=hevc " + extraArguments + " -")
            {
                UseShellExecute = false,
                RedirectStandardInput = true,
            };
            _mpv = Process.Start(info);
            _input = _mpv.StandardInput.BaseStream;
        }

        // mpv exits with 0 when asked to quit, and with an error code otherwise.
        public bool ClosedByUser
        {
            get
            {
                try { return _mpv.WaitForExit(2000) && _mpv.ExitCode == 0; }
                catch (InvalidOperationException) { return false; }
            }
        }

        public void Write(byte[] data, int count)
        {
            try
            {
                _input.Write(data, 0, count);
                _input.Flush(); // or the end of the frame would wait for the next one
            }
            catch (ObjectDisposedException) { throw new IOException("player closed"); }
        }

        // May be called while another thread is blocked in Write: killing mpv frees it.
        public void Dispose()
        {
            try { if (!_mpv.HasExited) _mpv.Kill(); }
            catch (InvalidOperationException) { }
            catch (Win32Exception) { }
        }
    }

    public static class MainMonitor
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct DEVMODE
        {
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
            public ushort SpecVersion, DriverVersion, Size, DriverExtra;
            public uint Fields;
            public int PositionX, PositionY;
            public uint Orientation, FixedOutput;
            public short Color, Duplex, YResolution, TTOption, Collate;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string FormName;
            public ushort LogPixels;
            public uint BitsPerPel, Width, Height, Flags, Frequency;
            public uint IcmMethod, IcmIntent, MediaType, DitherType, Reserved1, Reserved2, PanningWidth, PanningHeight;
        }

        [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        static extern bool EnumDisplaySettingsW(string device, int mode, ref DEVMODE result);

        // In physical pixels, whatever the Windows scaling.
        public static MonitorMode Get()
        {
            var m = new DEVMODE();
            m.Size = (ushort)Marshal.SizeOf(typeof(DEVMODE));
            if (!EnumDisplaySettingsW(null, -1, ref m)) throw new IOException("cannot read the monitor mode");
            uint hz = m.Frequency > 1 ? m.Frequency : 60; // 0 and 1 mean "hardware default"
            return new MonitorMode { Width = m.Width, Height = m.Height, MilliHertz = hz * 1000 };
        }
    }
}
