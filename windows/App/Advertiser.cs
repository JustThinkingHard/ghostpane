// Announces this PC on the local network with the mDNS service built into Windows 10 and 11.
using System;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Threading;

namespace Ghostpane
{
    public sealed class Advertiser : IDisposable
    {
        [StructLayout(LayoutKind.Sequential)]
        struct Request
        {
            public uint Version, InterfaceIndex;
            public IntPtr Instance;
            public IntPtr Callback;
            public IntPtr Context, Credentials;
            [MarshalAs(UnmanagedType.Bool)] public bool Unicast;
        }

        [UnmanagedFunctionPointer(CallingConvention.Winapi)]
        delegate void Completed(uint status, IntPtr context, IntPtr instance);

        [DllImport("dnsapi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        static extern IntPtr DnsServiceConstructInstance(string service, string host, IntPtr ip4, IntPtr ip6, ushort port,
            ushort priority, ushort weight, uint count,
            [MarshalAs(UnmanagedType.LPArray, ArraySubType = UnmanagedType.LPWStr)] string[] keys,
            [MarshalAs(UnmanagedType.LPArray, ArraySubType = UnmanagedType.LPWStr)] string[] values);
        [DllImport("dnsapi.dll", ExactSpelling = true)]
        static extern void DnsServiceFreeInstance(IntPtr instance);
        [DllImport("dnsapi.dll", ExactSpelling = true)]
        static extern uint DnsServiceRegister(ref Request request, IntPtr cancel);
        [DllImport("dnsapi.dll", ExactSpelling = true)]
        static extern uint DnsServiceDeRegister(ref Request request, IntPtr cancel);
        const uint Pending = 9506;

        readonly object _lock = new object();
        readonly AutoResetEvent _done = new AutoResetEvent(false);
        readonly Completed _callback; // kept alive for native code
        readonly Timer _timer;
        Request _request;
        volatile bool _registered; // read without the lock, which is held while waiting for Windows
        bool _disposed;
        uint _status;

        public uint LastStatus { get { return _status; } }

        public Advertiser(int port, string id)
        {
            _callback = (status, context, instance) =>
            {
                if (instance != IntPtr.Zero) DnsServiceFreeInstance(instance);
                _status = status;
                _done.Set();
            };
            string name = Environment.MachineName;
            _request.Version = 1;
            _request.Callback = Marshal.GetFunctionPointerForDelegate(_callback);
            _request.Instance = DnsServiceConstructInstance(name + "._ghostpane._tcp.local", name + ".local",
                IntPtr.Zero, IntPtr.Zero, (ushort)port, 0, 0, 1, new[] { "id" }, new[] { id });
            if (_request.Instance == IntPtr.Zero) throw new InvalidOperationException("cannot describe the service");
            _timer = new Timer(_ => Announce(), null, 0, Timeout.Infinite);
            // At login the network may not be up yet, and laptops change networks.
            NetworkChange.NetworkAddressChanged += OnNetworkChanged;
        }

        void OnNetworkChanged(object sender, EventArgs e)
        {
            lock (_lock) { if (!_disposed) _timer.Change(2000, Timeout.Infinite); } // changes come in bursts
        }

        void Announce()
        {
            lock (_lock)
            {
                if (_disposed) return;
                Withdraw();
                uint result = DnsServiceRegister(ref _request, IntPtr.Zero);
                if (result != Pending) _status = result;
                _registered = result == Pending && _done.WaitOne(5000) && _status == 0;
                if (!_registered) _timer.Change(30000, Timeout.Infinite);
            }
        }

        void Withdraw()
        {
            if (!_registered) return;
            _registered = false;
            if (DnsServiceDeRegister(ref _request, IntPtr.Zero) == Pending) _done.WaitOne(2000);
        }

        public bool Registered { get { return _registered; } }

        public void Dispose()
        {
            NetworkChange.NetworkAddressChanged -= OnNetworkChanged;
            lock (_lock)
            {
                if (_disposed) return;
                _disposed = true;
                _timer.Dispose();
                Withdraw();
                // The instance is not freed: a late callback may still use it.
            }
        }
    }
}
