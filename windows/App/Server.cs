// The PC side of docs/protocol.md. Portable: the tests also run it on macOS.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;

namespace Ghostpane
{
    public struct MonitorMode
    {
        public uint Width, Height, MilliHertz;
    }

    public interface IPlayer : IDisposable
    {
        void Write(byte[] data, int count); // throws IOException once the player has gone
        bool ClosedByUser { get; }
    }

    // What the server needs from the app. Called on background threads.
    public interface IHost
    {
        MonitorMode GetMonitor();
        IPlayer StartPlayer();
        void ShowCode(string mac, string code);
        void HideCode();
        void SetStatus(string mac); // null when no Mac is connected
    }

    // The PC's certificate and the Macs it trusts, kept in one folder.
    public sealed class Store
    {
        readonly string _macsPath;
        readonly object _lock = new object();
        readonly Dictionary<string, string> _macs = new Dictionary<string, string>(); // token hash -> name

        public X509Certificate2 Certificate { get; private set; }
        public byte[] Fingerprint { get; private set; }
        public string Id { get { return BitConverter.ToString(Fingerprint, 0, 8).Replace("-", "").ToLowerInvariant(); } }

        public Store(string folder, Func<byte[], byte[]> protect, Func<byte[], byte[]> unprotect)
        {
            Directory.CreateDirectory(folder);
            string certificatePath = Path.Combine(folder, "identity.bin");
            _macsPath = Path.Combine(folder, "macs.txt");
            byte[] pfx = null;
            if (File.Exists(certificatePath))
            {
                try { pfx = unprotect(File.ReadAllBytes(certificatePath)); Load(pfx); }
                catch (CryptographicException) { pfx = null; } // unreadable: start over, Macs must pair again
            }
            if (pfx == null)
            {
                pfx = CreateCertificate();
                WriteAtomically(certificatePath, protect(pfx));
                Load(pfx);
            }
            if (File.Exists(_macsPath))
            {
                foreach (string line in File.ReadAllLines(_macsPath))
                {
                    int tab = line.IndexOf('\t');
                    if (tab > 0) _macs[line.Substring(0, tab)] = line.Substring(tab + 1);
                }
            }
        }

        void Load(byte[] pfx)
        {
#pragma warning disable SYSLIB0057 // The replacement does not exist in .NET Framework.
            Certificate = new X509Certificate2(pfx, "", X509KeyStorageFlags.UserKeySet);
#pragma warning restore SYSLIB0057
            using (SHA256 sha = SHA256.Create()) Fingerprint = sha.ComputeHash(Certificate.RawData);
        }

        static byte[] CreateCertificate()
        {
            using (RSA key = RSA.Create())
            {
                key.KeySize = 2048;
                var request = new CertificateRequest("CN=Ghostpane", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                using (X509Certificate2 c = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddYears(50)))
                    return c.Export(X509ContentType.Pfx, "");
            }
        }

        static void WriteAtomically(string path, byte[] data)
        {
            string temporary = path + ".new";
            File.WriteAllBytes(temporary, data);
            if (File.Exists(path)) File.Replace(temporary, path, null);
            else File.Move(temporary, path);
        }

        public static string Hash(byte[] token)
        {
            using (SHA256 sha = SHA256.Create()) return Convert.ToBase64String(sha.ComputeHash(token));
        }

        // Looking up a hash of a 256-bit random token leaks nothing useful through timing.
        public bool Knows(byte[] token)
        {
            lock (_lock) return _macs.ContainsKey(Hash(token));
        }

        public void Add(byte[] token, string name)
        {
            lock (_lock) { _macs[Hash(token)] = name; Save(); }
        }

        // The id of a Mac is the hash of its token.
        public List<KeyValuePair<string, string>> Macs()
        {
            lock (_lock) return _macs.OrderBy(m => m.Value, StringComparer.CurrentCultureIgnoreCase).ThenBy(m => m.Key).ToList();
        }

        public void Forget(string id)
        {
            lock (_lock) { if (_macs.Remove(id)) Save(); }
        }

        void Save()
        {
            var text = new StringBuilder();
            foreach (var mac in _macs) text.Append(mac.Key).Append('\t').Append(mac.Value).Append('\n');
            WriteAtomically(_macsPath, Encoding.UTF8.GetBytes(text.ToString()));
        }
    }

    public sealed class Server : IDisposable
    {
        const byte Version = 2;
        const byte Hello = 1, Status = 2, Commit = 3, Reveal = 4, Token = 5, Mode = 6, Frame = 7, Ack = 8, Bye = 9;
        const byte Accepted = 0, EnterCode = 1, NotPaired = 2, Busy = 3, Locked = 4, WrongCode = 5, WrongVersion = 6;
        const int MaxFrame = 32 * 1024 * 1024;
        const int MaxClients = 16;
        const int MaxFailures = 5;
        static readonly TimeSpan LockTime = TimeSpan.FromMinutes(5);

        readonly Store _store;
        readonly IHost _host;
        TcpListener _listener;
        readonly object _lock = new object();
        readonly HashSet<TcpClient> _clients = new HashSet<TcpClient>();
        bool _disposed, _pairing;
        int _failures;
        DateTime _lockedUntil;
        TcpClient _active; // the Mac being displayed
        byte[] _activeToken;
        IPlayer _player;

        public int PairingTimeout = 120000; // the time to type the code, in ms

        public int Port { get { return ((IPEndPoint)_listener.LocalEndpoint).Port; } }

        public Server(Store store, IHost host, int preferredPort)
        {
            _store = store;
            _host = host;
            _listener = new TcpListener(IPAddress.IPv6Any, preferredPort);
            _listener.Server.DualMode = true;
            try { _listener.Start(); }
            catch (SocketException) // Port taken: any other works, since the Mac discovers it.
            {
                _listener = new TcpListener(IPAddress.IPv6Any, 0);
                _listener.Server.DualMode = true;
                _listener.Start();
            }
            new Thread(AcceptLoop) { IsBackground = true, Name = "accept" }.Start();
        }

        public void Dispose()
        {
            lock (_lock)
            {
                _disposed = true;
                foreach (TcpClient c in _clients) c.Close();
            }
            _listener.Stop();
        }

        // Also ends its session, if it is connected.
        public void Forget(string id)
        {
            _store.Forget(id);
            lock (_lock) { if (_active != null && Store.Hash(_activeToken) == id) _active.Close(); }
        }

        void AcceptLoop()
        {
            while (true)
            {
                TcpClient client;
                try { client = _listener.AcceptTcpClient(); }
                catch (SocketException) { if (_disposed) return; Thread.Sleep(100); continue; }
                catch (ObjectDisposedException) { return; }
                catch (InvalidOperationException) { return; }
                lock (_lock)
                {
                    if (_disposed || _clients.Count >= MaxClients) { client.Close(); continue; }
                    _clients.Add(client);
                }
                new Thread(() => Serve(client)) { IsBackground = true, Name = "client" }.Start();
            }
        }

        void Serve(TcpClient client)
        {
            try
            {
                client.NoDelay = true;
                client.ReceiveTimeout = client.SendTimeout = 10000;
                using (var tls = new SslStream(client.GetStream(), false))
                {
                    byte[] hello;
                    // Socket timeouts are per read, so bound the whole greeting as well.
                    using (new Timer(_ => client.Close(), null, 15000, Timeout.Infinite))
                    {
                        tls.AuthenticateAsServer(_store.Certificate, false, SslProtocols.Tls12, false);
                        hello = Receive(tls, Hello, 1024);
                    }
                    if (hello.Length < 1 || hello[0] != Version) { SendStatus(tls, WrongVersion); return; }
                    if (hello.Length < 34) return;
                    byte[] token = hello.Skip(2).Take(32).ToArray();
                    string name = CleanName(Encoding.UTF8.GetString(hello, 34, hello.Length - 34));

                    if (!_store.Knows(token))
                    {
                        if (hello[1] == 0) { SendStatus(tls, NotPaired); return; }
                        token = Pair(client, tls, name);
                        if (token == null) return;
                    }
                    if (!Claim(client, token)) { SendStatus(tls, Busy); return; }
                    try { Play(client, tls, name); }
                    finally { Release(); }
                }
            }
            // The other side went away or sent nonsense: either way, the session is over.
            catch (IOException) { }
            catch (AuthenticationException) { }
            catch (ObjectDisposedException) { }
            catch (InvalidOperationException) { }
            catch (SocketException) { }
            finally
            {
                client.Close();
                lock (_lock) _clients.Remove(client);
            }
        }

        // Returns the new token, or null if pairing failed.
        byte[] Pair(TcpClient client, Stream tls, string name)
        {
            byte refusal = Accepted;
            lock (_lock)
            {
                if (DateTime.UtcNow < _lockedUntil) refusal = Locked;
                else if (_pairing) refusal = Busy;
                else _pairing = true;
            }
            if (refusal != Accepted) { SendStatus(tls, refusal); return null; }

            bool paired = false;
            try
            {
                byte[] code = RandomDigits(6);
                _host.ShowCode(name, string.Concat(code.Select(d => d.ToString())));
                SendStatus(tls, EnterCode);
                client.ReceiveTimeout = PairingTimeout; // the user is typing
                for (int round = 0; round < code.Length; round++)
                {
                    byte[] macCommit = Receive(tls, Commit, 32);
                    client.ReceiveTimeout = 10000;
                    byte[] nonce = RandomBytes(32);
                    Send(tls, Commit, MakeCommit(nonce, 'P', round, code[round]));
                    byte[] macNonce = Receive(tls, Reveal, 32);
                    if (macNonce.Length != 32 || !macCommit.SequenceEqual(MakeCommit(macNonce, 'M', round, code[round])))
                    {
                        SendStatus(tls, WrongCode);
                        return null;
                    }
                    Send(tls, Reveal, nonce);
                }
                byte[] token = RandomBytes(32);
                _store.Add(token, name);
                Send(tls, Token, token);
                paired = true;
                return token;
            }
            finally
            {
                _host.HideCode();
                lock (_lock)
                {
                    _pairing = false;
                    _failures = paired ? 0 : _failures + 1;
                    if (_failures >= MaxFailures)
                    {
                        _failures = 0;
                        _lockedUntil = DateTime.UtcNow + LockTime;
                    }
                }
            }
        }

        byte[] MakeCommit(byte[] nonce, char role, int round, byte digit)
        {
            using (var hmac = new HMACSHA256(nonce))
                return hmac.ComputeHash(new[] { (byte)role, (byte)round, digit }.Concat(_store.Fingerprint).ToArray());
        }

        // One Mac at a time. A Mac that comes back, after sleep for instance,
        // replaces its own old session, which may not have timed out yet.
        bool Claim(TcpClient client, byte[] token)
        {
            lock (_lock)
            {
                if (_active != null)
                {
                    if (!_activeToken.SequenceEqual(token)) return false;
                    _active.Close();
                    if (_player != null) _player.Dispose();
                    DateTime deadline = DateTime.UtcNow.AddSeconds(5);
                    while (_active != null)
                    {
                        TimeSpan left = deadline - DateTime.UtcNow;
                        if (left <= TimeSpan.Zero || !Monitor.Wait(_lock, left)) return false;
                    }
                }
                _active = client;
                _activeToken = token;
                return true;
            }
        }

        void Release()
        {
            lock (_lock)
            {
                _active = null;
                _player = null;
                Monitor.PulseAll(_lock);
            }
        }

        void Play(TcpClient client, Stream tls, string name)
        {
            MonitorMode mode = _host.GetMonitor();
            SendStatus(tls, Accepted);
            Send(tls, Mode, BigEndian(mode.Width).Concat(BigEndian(mode.Height)).Concat(BigEndian(mode.MilliHertz)).ToArray());

            IPlayer player;
            try { player = _host.StartPlayer(); }
            catch (Exception) { Send(tls, Bye, new byte[] { 2 }); return; }
            using (player)
            {
                lock (_lock) _player = player;
                _host.SetStatus(name);
                try
                {
                    var none = new byte[0];
                    var buffer = new byte[256 * 1024];
                    client.ReceiveTimeout = 30000; // the Mac is creating its display
                    while (true)
                    {
                        int length = ReceiveInto(tls, Frame, ref buffer);
                        client.ReceiveTimeout = 10000; // it sends at least 10 frames per second
                        try { player.Write(buffer, length); }
                        catch (IOException)
                        {
                            Send(tls, Bye, new[] { (byte)(player.ClosedByUser ? 1 : 2) });
                            // Let the Mac hang up, or unread frames would reset the
                            // connection and could destroy the message.
                            while (true) ReceiveInto(tls, Frame, ref buffer);
                        }
                        Send(tls, Ack, none);
                    }
                }
                finally { _host.SetStatus(null); }
            }
        }

        static string CleanName(string name)
        {
            name = new string(name.Where(c => !char.IsControl(c)).Take(64).ToArray()).Trim();
            return name.Length > 0 ? name : "Mac";
        }

        static byte[] RandomBytes(int count)
        {
            var bytes = new byte[count];
            using (RandomNumberGenerator random = RandomNumberGenerator.Create()) random.GetBytes(bytes);
            return bytes;
        }

        static byte[] RandomDigits(int count)
        {
            var digits = new List<byte>();
            // Dropping 250 to 255 keeps every digit equally likely.
            while (digits.Count < count) digits.AddRange(RandomBytes(16).Where(b => b < 250).Select(b => (byte)(b % 10)));
            return digits.Take(count).ToArray();
        }

        static byte[] BigEndian(uint v)
        {
            return new[] { (byte)(v >> 24), (byte)(v >> 16), (byte)(v >> 8), (byte)v };
        }

        static void SendStatus(Stream s, byte status) { Send(s, Status, new[] { status }); }

        static void Send(Stream s, byte type, byte[] payload)
        {
            byte[] message = new[] { type }.Concat(BigEndian((uint)payload.Length)).Concat(payload).ToArray();
            s.Write(message, 0, message.Length);
            s.Flush();
        }

        static byte[] Receive(Stream s, byte type, int max)
        {
            var buffer = new byte[0];
            int length = ReceiveInto(s, type, ref buffer, max);
            return buffer.Take(length).ToArray();
        }

        static int ReceiveInto(Stream s, byte type, ref byte[] buffer, int max = MaxFrame)
        {
            var header = new byte[5];
            ReadFully(s, header, 5);
            long length = (long)header[1] << 24 | (long)header[2] << 16 | (long)header[3] << 8 | header[4];
            if (header[0] != type || length > max) throw new IOException("unexpected message");
            if (buffer.Length < length) buffer = new byte[length];
            ReadFully(s, buffer, (int)length);
            return (int)length;
        }

        static void ReadFully(Stream s, byte[] buffer, int count)
        {
            for (int at = 0; at < count;)
            {
                int n = s.Read(buffer, at, count - at);
                if (n <= 0) throw new IOException("connection closed");
                at += n;
            }
        }
    }
}
