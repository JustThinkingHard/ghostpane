# Ghostpane receiver. Run it on the PC first, then start ghostpane on the Mac.
# It tells the Mac the mode of the main monitor, then plays the video with mpv.
#   powershell -ExecutionPolicy Bypass -File receiver.ps1 [-Port 5000] [-Mpv C:\path\to\mpv.exe]
# Unencrypted and unauthenticated: use it on a trusted network only.
param(
    [int]$Port = 5000,
    [string]$Mpv = 'mpv.exe'
)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

public static class Ghostpane {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DEVMODE {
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

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplaySettingsW(string device, int mode, ref DEVMODE result);
    [DllImport("user32.dll")]
    static extern bool SetProcessDPIAware();

    // Physical size and refresh rate of the main monitor: "<width> <height> <hz>".
    public static string MainMonitor() {
        SetProcessDPIAware();
        DEVMODE m = new DEVMODE();
        m.Size = (ushort)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettingsW(null, -1, ref m)) throw new Exception("cannot read the monitor mode");
        uint hz = m.Frequency > 1 ? m.Frequency : 60; // 0 and 1 mean "hardware default"
        return m.Width + " " + m.Height + " " + hz;
    }

    // Copies on a background thread, flushing each read so that no frame waits in a buffer.
    public static Thread Copy(Stream from, Stream to) {
        Thread t = new Thread(delegate() {
            byte[] buffer = new byte[65536];
            try {
                int n;
                while ((n = from.Read(buffer, 0, buffer.Length)) > 0) {
                    to.Write(buffer, 0, n);
                    to.Flush();
                }
            } catch (IOException) {
            } catch (ObjectDisposedException) {
            }
        });
        t.IsBackground = true;
        t.Start();
        return t;
    }
}
'@

$command = Get-Command $Mpv -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $command) {
    Write-Host "mpv was not found. Install it from https://mpv.io/installation/ and add it to PATH, or pass -Mpv C:\path\to\mpv.exe"
    exit 1
}
$mpvArgs = '--no-config --profile=low-latency --untimed --fs --hwdec=d3d11va --no-audio --no-osc ' +
           '--cursor-autohide=always --input-terminal=no --title=Ghostpane --demuxer-lavf-format=hevc -'

$listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Any), $Port
$listener.Start()
try {
    $addresses = @(Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway } |
        ForEach-Object { $_.IPv4Address.IPAddress })
    if (-not $addresses) { $addresses = @('<address of this PC>') }
    $portArg = if ($Port -ne 5000) { " --port $Port" } else { '' }
    Write-Host 'On the Mac, run:'
    foreach ($a in $addresses) { Write-Host "  ./build/ghostpane$portArg $a" }

    while ($true) {
        Write-Host 'Waiting for the Mac (Ctrl+C to quit)...'
        # Polling, because PowerShell cannot interrupt a blocking accept.
        while (-not $listener.Pending()) { Start-Sleep -Milliseconds 100 }
        $client = $listener.AcceptTcpClient()
        $player = $null
        try {
            $client.NoDelay = $true
            # The Mac sends at least 10 frames per second, so silence means it is gone (asleep, off Wi-Fi).
            $client.ReceiveTimeout = 10000
            $net = $client.GetStream()
            $monitor = [Ghostpane]::MainMonitor()
            $hello = [System.Text.Encoding]::ASCII.GetBytes("GHOSTPANE 1 $monitor`n")
            $net.Write($hello, 0, $hello.Length)
            Write-Host "Connected to $($client.Client.RemoteEndPoint), monitor: $monitor. Press q in the video to stop."

            $info = New-Object System.Diagnostics.ProcessStartInfo $command.Source, $mpvArgs
            $info.UseShellExecute = $false
            $info.RedirectStandardInput = $true
            $player = [System.Diagnostics.Process]::Start($info)
            $copy = [Ghostpane]::Copy($net, $player.StandardInput.BaseStream)
            while ($copy.IsAlive -and -not $player.HasExited) { Start-Sleep -Milliseconds 100 }
            Write-Host 'Disconnected.'
        } catch {
            Write-Host "Connection failed: $_"
        } finally {
            $client.Close()
            if ($player -and -not $player.HasExited) { $player.Kill() }
        }
    }
} finally {
    $listener.Stop()
}
