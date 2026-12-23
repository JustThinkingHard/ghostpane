// usage: FakePc <folder> <port> <width> <height> <hz> [Mb/s limit] [close-after-frames]
// Prints events, one per line. Commands on stdin: "forget", "freeze", "quit".
using System;
using System.IO;
using System.Threading;
using Ghostpane;

static class FakePc
{
    sealed class Player : IPlayer
    {
        readonly FileStream _file;
        readonly double _bytesPerSecond;
        readonly int _closeAfter;
        int _frames;
        volatile bool _disposed;
        public Player(string path, double megabits, int closeAfter)
        {
            _file = File.Create(path);
            _bytesPerSecond = megabits * 1e6 / 8;
            _closeAfter = closeAfter;
        }
        public bool ClosedByUser { get { return true; } }
        public void Write(byte[] data, int count)
        {
            while (Frozen && !_disposed) Thread.Sleep(20);
            if (_disposed || (_closeAfter > 0 && _frames >= _closeAfter)) throw new IOException();
            _file.Write(data, 0, count);
            _frames++;
            if (_bytesPerSecond > 0) Thread.Sleep((int)(count / _bytesPerSecond * 1000));
        }
        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _file.Dispose();
            Say("player closed after " + _frames + " frames");
        }
    }

    sealed class Host : IHost
    {
        public MonitorMode Mode;
        public string Output;
        public double Megabits;
        public int CloseAfter;
        public MonitorMode GetMonitor() { return Mode; }
        public IPlayer StartPlayer() { return new Player(Output, Megabits, CloseAfter); }
        public void ShowCode(string mac, string code) { Say("code " + code + " for " + mac); }
        public void HideCode() { Say("code hidden"); }
        public void SetStatus(string mac) { Say("status " + (mac ?? "idle")); }
    }

    static volatile bool Frozen;

    static void Say(string line) { lock (typeof(FakePc)) { Console.WriteLine(line); Console.Out.Flush(); } }

    static void Main(string[] a)
    {
        var host = new Host
        {
            Mode = new MonitorMode { Width = uint.Parse(a[2]), Height = uint.Parse(a[3]), MilliHertz = uint.Parse(a[4]) * 1000 },
            Output = Path.Combine(a[0], "video.hevc"),
            Megabits = a.Length > 5 ? double.Parse(a[5]) : 0,
            CloseAfter = a.Length > 6 ? int.Parse(a[6]) : 0,
        };
        var store = new Store(a[0], b => b, b => b);
        using (var server = new Server(store, host, int.Parse(a[1])) { PairingTimeout = 5000 })
        {
            Say("listening " + server.Port + " id " + store.Id);
            string line;
            while ((line = Console.ReadLine()) != null && line != "quit")
            {
                if (line == "forget") foreach (var mac in store.Macs()) server.Forget(mac.Key);
                if (line == "freeze") Frozen = true;
            }
        }
    }
}
