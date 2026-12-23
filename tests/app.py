#!/usr/bin/env python3
"""End-to-end test of Ghostpane.app: display creation, discovery, reconnection.
Shows a real virtual display for a few seconds. usage: like run.py"""
import os, plistlib, subprocess, tempfile, time
import run as t

APP = os.path.join(t.BUILD, 'app.noindex/Ghostpane.app/Contents/MacOS/Ghostpane')

def displays():
    return subprocess.run(['system_profiler', 'SPDisplaysDataType'], capture_output=True, text=True).stdout

# Runs the app in a temporary home folder, already paired.
def launch(target, typed):
    home = tempfile.mkdtemp(prefix='ghostpane-home-')
    folder = os.path.join(home, 'Library/Application Support/Ghostpane')
    os.makedirs(folder)
    with open(os.path.join(t.TMP, 'app.pairing'), 'rb') as f: saved = plistlib.load(f)
    pairing = {'name': 'Test PC', 'fingerprint': saved['f'], 'token': saved['t'], 'typed': typed}
    with open(os.path.join(folder, 'pairings.plist'), 'wb') as f: plistlib.dump({target: pairing}, f)
    return subprocess.Popen([APP, '-target', target, '-testPattern', 'YES'],
                            env=dict(os.environ, CFFIXED_USER_HOME=home))

def main():
    pc = t.PC('app', '2560 1440 60')
    m = t.pair(pc, 'app'); m.wait_for('done'); pc.wait_for('status idle')
    port, advert = pc.port, None
    app = launch(f'127.0.0.1:{port}', True)
    try:
        pc.wait_for('status Test|status (?!idle)', 15); time.sleep(2)
        info = displays(); assert 'Ghostpane' in info and '2560 x 1440' in info, info
        print('ok   connects at launch and creates the display', flush=True)

        pc.stop(); time.sleep(1); assert 'Ghostpane' in displays(), 'the display went away too soon'
        pc = t.PC('app', '2560 1440 60', port=port); pc.wait_for('status (?!idle)', 10); time.sleep(1.5)
        t.check_video(pc, '2560x1440')
        print('ok   reconnects when the PC restarts, keeping the display', flush=True)

        pc.stop(); pc = t.PC('app', '1920 1080 60', port=port); pc.wait_for('status (?!idle)', 15); time.sleep(2)
        assert '1920 x 1080' in displays()
        print('ok   follows a change of monitor', flush=True)

        app.terminate(); app.wait(5); pc.wait_for('status idle'); time.sleep(.5)
        assert 'Ghostpane' not in displays()
        print('ok   removes the display on exit', flush=True)

        # Found over mDNS, and appearing only after the app has started.
        app = launch(pc.id, False); time.sleep(1)
        advert = subprocess.Popen(['dns-sd', '-R', 'Ghostpane test', '_ghostpane._tcp', 'local', str(port),
                                   'id=' + pc.id], stdout=subprocess.DEVNULL)
        pc.wait_for('status (?!idle)', 15)
        print('ok   discovers the PC and connects by itself', flush=True)
    finally:
        if advert: advert.kill()
        app.kill(); pc.stop()

if __name__ == '__main__': main()
