#!/usr/bin/env python3
"""Screenshot orchestrator for the store screenshots (see run.sh).

Runs on the Mac next to the simulator. The integration test app/integration_test/appstore_shots_test.dart
talks to it over http://127.0.0.1:8765 to drive two fictional peers (Hà, Tuan) through the `nv` CLI and
to take simulator screenshots at the right moments. Raw shots land in <out-dir> as <lang>_<name>.png.

  python3 orch.py <sim-udid> <nv-binary> <out-dir>
"""
import os, secrets, subprocess, sys, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

UDID, NV, OUT = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(OUT, exist_ok=True)

class Peer:
    def __init__(self, who, name):
        self.who, self.name = who, name
        self.dir = os.path.join(OUT, '.peers', who)  # throwaway identities, wiped with <out-dir>
        os.makedirs(self.dir, exist_ok=True)
        self.env = dict(os.environ, NV_KEY=secrets.token_hex(32))
        self.proc, self.lines, self.lock = None, [], threading.Lock()
        self.run('init', name)

    def run(self, *args):
        r = subprocess.run([NV, '--dir', self.dir, *args], env=self.env, capture_output=True, text=True, timeout=60)
        print(f'[{self.who}] {args[0]} -> rc={r.returncode} {r.stdout.strip()[:300]} {r.stderr.strip()[:300]}', flush=True)
        return r.stdout

    def start(self, *args):
        self.stop()
        self.lines = []
        self.proc = subprocess.Popen([NV, '--dir', self.dir, *args], env=self.env, text=True,
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=1)
        def read(p=self.proc):
            for l in p.stdout:
                l = l.rstrip('\n')
                print(f'[{self.who}] {l[:300]}', flush=True)
                with self.lock:
                    self.lines.append(l)
        threading.Thread(target=read, daemon=True).start()

    def wait(self, prefix, timeout=90):
        end = time.time() + timeout
        while time.time() < end:
            with self.lock:
                for l in self.lines:
                    if l.startswith(prefix):
                        return l
            time.sleep(0.1)
        raise TimeoutError(f'{self.who}: no line starting with {prefix!r}')

    def send(self, text):
        self.proc.stdin.write(text + '\n')
        self.proc.stdin.flush()

    def stop(self):
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        self.proc = None

PEERS = {'ha': Peer('ha', 'Hà'), 'tuan': Peer('tuan', 'Tuan')}

class H(BaseHTTPRequestHandler):
    def _reply(self, code, body):
        b = body.encode()
        self.send_response(code)
        self.send_header('Content-Length', str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def handle_req(self, body):
        u = urllib.parse.urlparse(self.path)
        q = {k: v[0] for k, v in urllib.parse.parse_qs(u.query).items()}
        p = PEERS.get(q.get('who', ''))
        cmd = u.path.strip('/')
        if cmd == 'join':        # start joining the app's ceremony with this invite
            p.start('join-invite', body.strip())
            return p.wait('SEAL')
        if cmd == 'pick':        # the code the app (creator) shows for this joiner
            p.send(body.strip())
            return 'ok'
        if cmd == 'wait':
            return p.wait(q['prefix'], float(q.get('timeout', 90)))
        if cmd == 'call':        # raw API call as this peer
            p.stop()
            return p.run('call', body)
        if cmd == 'syncjoin':    # join the app's sync session; returns the final status line
            p.start('join', body.strip())
            end = time.time() + 60
            while time.time() < end:
                with p.lock:
                    done = [l for l in p.lines if l.startswith('STATUS') and any(f'"state":"{x}"' in l for x in ('done', 'error', 'closed'))]
                if done:
                    return done[-1]
                time.sleep(0.2)
            raise TimeoutError('sync join timed out')
        if cmd == 'stop':
            p.stop()
            return 'ok'
        if cmd == 'shot':
            path = os.path.join(OUT, q['name'] + '.png')
            subprocess.run(['xcrun', 'simctl', 'io', UDID, 'screenshot', '--type=png', path],
                           check=True, capture_output=True, timeout=60)
            print(f'[shot] {path}', flush=True)
            return 'ok'
        if cmd == 'log':
            print(f'[test] {body}', flush=True)
            return 'ok'
        if cmd == 'quit':
            for x in PEERS.values():
                x.stop()
            threading.Thread(target=srv.shutdown, daemon=True).start()
            return 'bye'
        return 'unknown'

    def do_GET(self):
        self.do_POST()

    def do_POST(self):
        n = int(self.headers.get('Content-Length') or 0)
        body = self.rfile.read(n).decode() if n else ''
        try:
            self._reply(200, self.handle_req(body))
        except Exception as e:
            print(f'[error] {self.path}: {e!r}', flush=True)
            self._reply(500, repr(e))

    def log_message(self, *a):
        pass

srv = ThreadingHTTPServer(('127.0.0.1', 8765), H)
print('ready', flush=True)
srv.serve_forever()
