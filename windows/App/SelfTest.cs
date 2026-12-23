// "Ghostpane.exe --self-test <log file>": checks what depends on Windows, on
// this machine. Used by the automated builds, and to diagnose a PC.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Security.Cryptography;
using System.Threading;

namespace Ghostpane
{
    static class SelfTest
    {
        public static int Run(string logPath)
        {
            string folder = Path.Combine(Path.GetTempPath(), "ghostpane-" + Guid.NewGuid().ToString("N"));
            var tests = new Dictionary<string, Func<string>>
            {
                { "monitor", () => { MonitorMode m = MainMonitor.Get(); return m.Width + "x" + m.Height + " @ " + m.MilliHertz / 1000; } },
                { "identity", () => Identity(folder) },
                { "discovery", () => Discovery() },
                { "code window", () => { using (var w = new CodeWindow("Test Mac", "123456")) { w.Show(); w.Refresh(); return w.ClientSize.ToString(); } } },
                { "player", () => Player() },
            };
            int failures = 0;
            using (var log = new StreamWriter(logPath))
            {
                foreach (var test in tests)
                {
                    try { log.WriteLine("ok   " + test.Key + ": " + test.Value()); }
                    catch (Exception e) { failures++; log.WriteLine("FAIL " + test.Key + ": " + e.GetType().Name + ": " + e.Message); }
                    log.Flush();
                }
            }
            try { Directory.Delete(folder, true); } catch (IOException) { }
            return failures;
        }

        static string Identity(string folder)
        {
            Func<byte[], byte[]> protect = d => ProtectedData.Protect(d, null, DataProtectionScope.CurrentUser);
            Func<byte[], byte[]> unprotect = d => ProtectedData.Unprotect(d, null, DataProtectionScope.CurrentUser);
            var first = new Store(folder, protect, unprotect);
            first.Add(new byte[32], "Mac");
            var second = new Store(folder, protect, unprotect);
            if (first.Id != second.Id || !second.Knows(new byte[32]) || !second.Certificate.HasPrivateKey)
                throw new Exception("not saved");
            return first.Id;
        }

        static string Discovery()
        {
            using (var a = new Advertiser(47800, "0123456789abcdef"))
            {
                for (int i = 0; i < 80 && !a.Registered; i++) Thread.Sleep(100);
                if (!a.Registered) throw new Exception("not registered, status " + a.LastStatus);
                return "registered";
            }
        }

        // mpv must start, accept input, and exit with an error on data that is not video.
        static string Player()
        {
            using (var player = new MpvPlayer(AppDomain.CurrentDomain.BaseDirectory, "--vo=null --hwdec=no"))
            {
                var junk = new byte[1000];
                try { for (int i = 0; i < 20; i++) { player.Write(junk, junk.Length); Thread.Sleep(50); } }
                catch (IOException) { throw new Exception("mpv exited early, by itself: " + player.ClosedByUser); }
                return "running";
            }
        }
    }
}
