#!/usr/bin/env python3
"""Runs the real Mac link against the real PC server, and both against attackers.
usage: tests/run.py <FakePc.dll or .exe> [mac|raw]
"make test" runs everything. "raw" runs only what needs no Mac, for Windows."""
import hashlib, hmac, os, queue, re, socket, ssl, struct, subprocess, sys, tempfile, threading, time
from concurrent.futures import ThreadPoolExecutor

FAKE_PC = os.path.abspath(sys.argv[1])
FAKE_PC = [FAKE_PC] if FAKE_PC.endswith('.exe') else ['dotnet', FAKE_PC]
BUILD = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'build')
TMP = tempfile.mkdtemp(prefix='ghostpane-test-')
HELLO, STATUS, COMMIT, REVEAL, TOKEN, MODE, FRAME, ACK, BYE = range(1, 10)

class Proc:
    def __init__(self, *args):
        self.p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.lines, self.q = [], queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()
    def _read(self):
        for line in self.p.stdout:
            self.lines.append(line.strip()); self.q.put(line.strip())
        self.q.put(None)
    def wait_for(self, pattern, timeout=15):
        end = time.time() + timeout
        while True:
            try: line = self.q.get(timeout=max(0.01, end - time.time()))
            except queue.Empty: line = None
            if line is None: raise AssertionError(f'expected {pattern!r}, got {self.lines[-8:]}')
            m = re.search(pattern, line)
            if m: return m
    def say(self, text): self.p.stdin.write(text + '\n'); self.p.stdin.flush()
    def stop(self):
        if self.p.poll() is None: self.p.kill()
        self.p.wait()

class PC(Proc):
    def __init__(self, folder, mode='1280 720 60', limit=0, close_after=0, port=0):
        self.folder = os.path.join(TMP, folder); os.makedirs(self.folder, exist_ok=True)
        super().__init__(*FAKE_PC, self.folder, str(port), *mode.split(), str(limit), str(close_after))
        m = self.wait_for(r'listening (\d+) id (\w+)', 30)
        self.port, self.id = int(m[1]), m[2]
    def code(self): return self.wait_for(r'code (\d{6}) for')[1]

def mac(port, name, seconds=1, may_pair=1):
    return Proc(os.path.join(BUILD, 'link_test'), str(port), os.path.join(TMP, name + '.pairing'), str(seconds), str(may_pair))

def pair(pc, name, seconds=1):
    m = mac(pc.port, name, seconds)
    code = pc.code(); m.wait_for('needs code'); m.say(code)
    assert m.wait_for(r'paired (\w+)')[1] == pc.id
    return m

def check_video(pc, size):
    out = subprocess.run([os.path.join(BUILD, 'hevc_check'), os.path.join(pc.folder, 'video.hevc')], capture_output=True, text=True).stdout
    m = re.match(r'(\S+) frames=(\d+) bad=(\d+) delimiters=(\d+)', out)
    # The last frame may be cut short, if the file was closed while writing it.
    assert m and m[1] == size and int(m[2]) > 10 and int(m[3]) <= 1, out
    return out.strip()

# A hostile or broken Mac, speaking the protocol by hand.
class RawMac:
    def __init__(self, port):
        c = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT); c.check_hostname = False; c.verify_mode = ssl.CERT_NONE
        self.s = c.wrap_socket(socket.create_connection(('127.0.0.1', port), 10)); self.s.settimeout(12)
        self.fp = hashlib.sha256(self.s.getpeercert(True)).digest()
    def send(self, t, d=b''): self.s.sendall(struct.pack('>BI', t, len(d)) + d)
    def hello(self, version=2, may=1, token=bytes(32)): self.send(HELLO, bytes([version, may]) + token + b'Evil\nMac')
    def exact(self, n):
        b = b''
        while len(b) < n:
            c = self.s.recv(n - len(b))
            if not c: raise EOFError
            b += c
        return b
    def recv(self):
        t, n = struct.unpack('>BI', self.exact(5)); return t, self.exact(n)
    def pair(self, code):
        assert self.recv() == (STATUS, b'\1')
        for i, digit in enumerate(map(int, code)):
            n = os.urandom(32); self.send(COMMIT, commit(n, b'M', i, digit, self.fp))
            t, theirs = self.recv(); assert t == COMMIT
            self.send(REVEAL, n); t, nonce = self.recv()
            assert t == REVEAL and commit(nonce, b'P', i, digit, self.fp) == theirs
        t, token = self.recv(); assert t == TOKEN and len(token) == 32
        return token
    def accepted(self):
        assert self.recv() == (STATUS, b'\0')
        t, mode = self.recv(); assert t == MODE
        return struct.unpack('>III', mode)
    def closed(self):
        try: return self.s.recv(1) == b''
        except (ConnectionError, ssl.SSLError): return True

def commit(nonce, role, i, digit, fp): return hmac.new(nonce, role + bytes([i, digit]) + fp, hashlib.sha256).digest()

def t_pair_stream_reconnect():
    pc = PC('a')
    m = pair(pc, 'a', 3); pc.wait_for('status Test Mac'); m.wait_for('monitor 1280x720 60'); m.wait_for('done')
    pc.wait_for('status idle'); video = check_video(pc, '1280x720')
    assert 'code hidden' in pc.lines
    m = mac(pc.port, 'a', 1, 0); m.wait_for('monitor'); m.wait_for('done') # no code, no user
    assert not any('code' in l for l in m.lines)
    port = pc.port; pc.stop(); pc = PC('a', port=port) # the PC restarts
    m = mac(pc.port, 'a', 1, 0); m.wait_for('monitor'); m.wait_for('done')
    pc.wait_for('status idle'); pc.say('forget'); time.sleep(.3)
    mac(pc.port, 'a', 1, 0).wait_for('ended 2: .*does not know')
    m = pair(pc, 'a'); m.wait_for('done'); pc.stop() # pairing again replaces the old one
    return video

def t_modes():
    out = []
    for i, (mode, size) in enumerate([('2560 1440 144', '2560x1440'), ('3840 2160 60', '3840x2160')]):
        pc = PC(f'mode{i}', mode); m = pair(pc, f'mode{i}', 4.5); m.wait_for('stats'); s = m.wait_for(r'fps=(\d+).*latency=([\d.]+)')
        m.wait_for('done'); pc.wait_for('status idle'); check_video(pc, size); pc.stop()
        assert int(s[1]) > int(mode.split()[2]) * .9, s[0]
        out.append(s[0])
    return '; '.join(out)

def t_slow_link():
    pc = PC('slow', '2560 1440 144', limit=15); m = pair(pc, 'slow', 8.5)
    s = [m.wait_for(r'fps=(\d+).*latency=([\d.]+).*skipped=(\d+)') for _ in range(4)]
    m.wait_for('done'); pc.stop()
    assert float(s[-1][2]) < 300 and int(s[-1][3]) > 0, [x[0] for x in s]
    return s[-1][0]

def t_closed_on_pc():
    pc = PC('close', close_after=30); m = pair(pc, 'close', 20); m.wait_for('ended 1:'); pc.wait_for('status idle')
    pc.stop()

def t_pc_dies_or_freezes():
    pc = PC('die'); m = pair(pc, 'die', 30); time.sleep(1); pc.stop(); m.wait_for('ended 0:', 5)
    pc = PC('freeze'); m = pair(pc, 'freeze', 40); m.wait_for('stats'); pc.say('freeze'); m.wait_for('ended 0: .*stopped responding', 12)
    # The same Mac comes back although the PC still holds the old session.
    m = mac(pc.port, 'freeze', 30, 0); m.wait_for('monitor', 8); pc.stop()

def t_busy_and_takeover():
    pc = PC('busy'); m1 = pair(pc, 'm1', 30); m1.wait_for('monitor')
    m2 = mac(pc.port, 'm2'); code = pc.code(); m2.wait_for('needs code')
    mac(pc.port, 'm3').wait_for('ended 2: .*in use') # one pairing at a time
    m2.say(code); m2.wait_for('paired'); m2.wait_for('ended 2: .*in use')
    m = mac(pc.port, 'm1', 1, 0); m.wait_for('monitor'); m.wait_for('done'); m1.wait_for('ended 0'); pc.stop()

def t_wrong_code_then_lock():
    pc = PC('lock')
    for i in range(5):
        m = mac(pc.port, 'lock'); code = pc.code(); m.wait_for('needs code')
        wrong = code[:i] + str((int(code[i]) + 1) % 10) + code[i+1:] # wrong at each position in turn
        m.say(wrong); m.wait_for('ended 2: Wrong code'); pc.wait_for('code hidden')
    mac(pc.port, 'lock').wait_for('ended 2: Too many'); assert not os.path.exists(os.path.join(TMP, 'lock.pairing')); pc.stop()

def t_code_timeout():
    pc = PC('timeout'); m = mac(pc.port, 'timeout'); pc.code(); m.wait_for('ended 0', 8); pc.wait_for('code hidden'); pc.stop()

def t_impostor_pc():
    real = PC('real'); m = pair(real, 'imp'); m.wait_for('done'); port = real.port; real.stop()
    fake = PC('fake', port=port); m = mac(port, 'imp'); m.wait_for('ended 2: This is not the PC')
    assert not any(l.startswith('code') for l in fake.lines); fake.stop()

# A PC that does not know the code, or that skips pairing altogether.
def t_lying_pc():
    key, crt = os.path.join(TMP, 'k.pem'), os.path.join(TMP, 'c.pem')
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', key, '-out', crt, '-subj', '/CN=x', '-days', '9'], check=True, capture_output=True)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(crt, key)
    fp = hashlib.sha256(ssl.PEM_cert_to_DER_cert(open(crt).read())).digest()
    def run(script, expected, may_pair=1):
        l = socket.create_server(('127.0.0.1', 0)); m = mac(l.getsockname()[1], 'lying', 1, may_pair)
        c = RawMac.__new__(RawMac); c.s = ctx.wrap_socket(l.accept()[0], server_side=True); c.s.settimeout(5)
        assert c.recv()[0] == HELLO
        script(c, m); m.wait_for(expected); l.close()
        assert not any(l.startswith(('monitor', 'paired')) for l in m.lines), m.lines
    mode = struct.pack('>III', 1280, 720, 60000)
    run(lambda c, m: (c.send(STATUS, b'\0'), c.send(MODE, mode)), 'ended 0')
    run(lambda c, m: c.send(TOKEN, bytes(32)), 'ended 0')
    run(lambda c, m: c.send(STATUS, b'\1'), 'ended 0', 0) # asks for a code nobody requested
    run(lambda c, m: c.send(STATUS, bytes(100000)), 'ended 0')
    def guess(c, m):
        c.send(STATUS, b'\1'); m.wait_for('needs code'); m.say('123456'); c.recv()
        n = os.urandom(32); c.send(COMMIT, commit(n, b'P', 0, 7, fp)); c.recv(); c.send(REVEAL, n)
    run(guess, 'could not prove')
    def early_token(c, m):
        c.send(STATUS, b'\1'); m.wait_for('needs code'); m.say('123456'); c.recv(); c.send(TOKEN, bytes(32))
    run(early_token, 'ended 0')
    def reflect(c, m): # sends the Mac's own proof back
        c.send(STATUS, b'\1'); m.wait_for('needs code'); m.say('123456')
        c.send(COMMIT, c.recv()[1]); c.send(REVEAL, c.recv()[1])
    run(reflect, 'could not prove')

def t_raw_session():
    pc = PC('raw', close_after=300)
    r = RawMac(pc.port); r.hello(); token = r.pair(pc.code()); assert r.accepted() == (1280, 720, 60000)
    frames = [os.urandom(n) for n in (0, 1, 16384, 300000, 2000000)] + [os.urandom(40000)] * 200
    start = time.time()
    for f in frames: r.send(FRAME, f); assert r.recv() == (ACK, b'')
    speed = sum(map(len, frames)) * 8e-6 / (time.time() - start)
    r.s.close(); pc.wait_for('player closed') # Windows does not share the file before
    with open(os.path.join(pc.folder, 'video.hevc'), 'rb') as f: assert f.read() == b''.join(frames)
    r = RawMac(pc.port); r.hello(may=0, token=token); r.accepted()
    for _ in range(300): r.send(FRAME, b'x'); assert r.recv() == (ACK, b'')
    r.send(FRAME, b'x'); assert r.recv() == (BYE, b'\1'); r.s.close(); pc.wait_for('status idle')
    port = pc.port; pc.stop(); pc = PC('raw', port=port) # identity and pairing survive a restart
    r2 = RawMac(pc.port); assert r2.fp == r.fp; r2.hello(may=0, token=token); r2.accepted(); pc.stop()
    return f'{speed:.0f} Mb/s'

def t_hostile_mac():
    pc = PC('hostile')
    r = RawMac(pc.port); r.hello(may=0, token=os.urandom(32)); assert r.recv() == (STATUS, b'\2') and r.closed()
    r = RawMac(pc.port); r.hello(version=9); assert r.recv() == (STATUS, b'\6')
    r = RawMac(pc.port); r.send(FRAME, b'x'); assert r.closed()
    r = RawMac(pc.port); r.s.sendall(b'\1\xff\xff\xff\xff'); assert r.closed()
    r = RawMac(pc.port); r.hello(); assert pc.wait_for(r'code \d+ for (.*)')[1] == 'EvilMac'
    assert r.recv() == (STATUS, b'\1'); r.send(FRAME, b'x'); assert r.closed() # skips the code
    r = RawMac(pc.port); r.hello(); code = pc.code(); r.recv() # a right first digit is not enough
    for i, digit in enumerate([int(code[0]), (int(code[1]) + 1) % 10]):
        n = os.urandom(32); r.send(COMMIT, commit(n, b'M', i, digit, r.fp)); assert r.recv()[0] == COMMIT
        r.send(REVEAL, n); answer = r.recv()
    assert answer == (STATUS, b'\5') and r.closed()
    s = socket.create_connection(('127.0.0.1', pc.port)); s.sendall(b'GET / HTTP/1.0\r\n\r\n'); s.close()
    idle = [socket.create_connection(('127.0.0.1', pc.port)) for _ in range(40)] # flood
    time.sleep(.3); [s.close() for s in idle]; time.sleep(.5)
    r = RawMac(pc.port); r.hello(); r.pair(pc.code()); r.accepted(); pc.stop()

TESTS = {k[2:]: f for k, f in globals().items() if k.startswith('t_')}
if 'raw' in sys.argv[2:]: TESTS = {k: TESTS[k] for k in ('raw_session', 'hostile_mac')}
def run(item):
    start = time.time()
    try: result, note = 'ok  ', item[1]() or ''
    except Exception as e: result, note = 'FAIL', f'{type(e).__name__}: {e}'
    print(f'{result} {item[0]} ({time.time() - start:.0f}s) {note}', flush=True); return result == 'ok  '
if __name__ == '__main__':
    timing = [(k, TESTS.pop(k)) for k in ('modes', 'slow_link') if k in TESTS] # measured alone
    with ThreadPoolExecutor(6) as pool: ok = list(pool.map(run, TESTS.items()))
    ok += [run(t) for t in timing]
    sys.exit(0 if all(ok) else 1)
