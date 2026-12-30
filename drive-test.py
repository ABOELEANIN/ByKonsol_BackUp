#!/usr/bin/env python3
"""Tries drive.py against a small imitation of Google Drive on this machine: python3 drive-test.py"""
import hashlib, http.server, json, os, re, subprocess, sys, tempfile, threading, urllib.parse

S = {'files': {}, 'n': 0, 'busy': 2, 'sessions': {}, 'damage': False}
HERE = os.path.dirname(os.path.abspath(__file__))


class Drive(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def say(self, code, body=b'', **headers):
        body = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        for k, v in headers.items(): self.send_header(k, v)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do(self):
        body = self.rfile.read(int(self.headers.get('Content-Length') or 0))
        url = urllib.parse.urlparse(self.path); q = dict(urllib.parse.parse_qsl(url.query)); F = S['files']
        if S['busy']:
            S['busy'] -= 1
            return self.say(503)
        if url.path.startswith('/session/'):
            i, meta = S['sessions'][url.path[9:]]
            F.setdefault(i, {}).update(meta, id=i, data=body)
            return self.say(200, {'id': i, 'md5Checksum': 'x' if S['damage'] else hashlib.md5(body).hexdigest()})
        if self.headers.get('Authorization') != 'Bearer t' or q.get('supportsAllDrives') != 'true': return self.say(401)
        i = url.path.split('/files')[1].strip('/')
        meta = json.loads(body) if body else {}
        if url.path.startswith('/upload'):
            S['n'] += 1; s = str(S['n'])
            S['sessions'][s] = (i or 'f' + s, meta)
            return self.say(200, Location=f'http://127.0.0.1:{self.server.server_port}/session/{s}')
        if self.command == 'POST':
            S['n'] += 1; i = 'd' + str(S['n']); F[i] = {**meta, 'id': i}
            return self.say(200, {'id': i})
        if self.command == 'PATCH':
            F[i].update(meta); return self.say(200, {'id': i})
        if self.command == 'DELETE':
            for k in [k for k, f in F.items() if k == i or i in f['parents']]: del F[k]
            return self.say(204)
        if i: return self.say(200, F[i]['data'])
        parent = re.search(r"'(\w+)' in parents", q['q']); folder = "mimeType='" in q['q']; files = "mimeType!=" in q['q']
        out = [f for f in F.values() if (not parent or parent[1] in f['parents']) and (not folder or 'data' not in f) and (not files or 'data' in f) and ('making' not in q['q'] or f['name'].startswith('making'))]
        at = int(q.get('pageToken', 0)); page = out[at:at + 2]
        self.say(200, {'files': [{'id': f['id'], 'name': f['name'], **({'size': str(len(f['data'])), 'md5Checksum': hashlib.md5(f['data']).hexdigest()} if 'data' in f else {})} for f in page],
                       **({'nextPageToken': str(at + 2)} if at + 2 < len(out) else {})})
    do_GET = do_POST = do_PATCH = do_PUT = do_DELETE = do


server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Drive)
threading.Thread(target=server.serve_forever, daemon=True).start()
work = tempfile.mkdtemp(); os.chdir(work)
json.dump({'drive': 'root', 'account': 'a', 'provider': 'p'}, open('conf.json', 'w'))
env = {**os.environ, 'DRIVE_API': f'http://127.0.0.1:{server.server_port}', 'DRIVE_TOKEN': 't', 'DRIVE_CONF': work + '/conf.json', 'DRIVE_WAIT': '0'}


def run(*a, ok=True):
    r = subprocess.run([sys.executable, HERE + '/drive.py', *a], env=env, capture_output=True, text=True)
    assert (r.returncode == 0) == ok, (a, r.returncode, r.stderr[-900:])
    return r.stdout.split()


def write(name, text): open(name, 'w').write(text)


write('one', 'first'); write('two', 'second'); write('three', 'third')
assert run('tags') == []                                          # empty, after two answers "busy"
run('put', 'db-20261230_0100', 'one', 'two', 'three')
run('put', 'db-20261229_0100', 'one')
run('put', 'db-20261228_0100', 'one')
assert run('tags') == ['db-20261228_0100', 'db-20261229_0100', 'db-20261230_0100']  # more than one page
assert run('files', 'db-20261230_0100') == ['one', 'three', 'two']
write('two', 'changed'); run('put', 'db-20261230_0100', 'two')    # replaces, does not double
assert run('files', 'db-20261230_0100') == ['one', 'three', 'two']
os.mkdir('back'); os.chdir('back')
run('get', 'db-20261230_0100', 't*'); assert sorted(os.listdir()) == ['three', 'two'] and open('two').read() == 'changed'
run('get', 'db-20261230_0100', 'nothing*', ok=False)
run('get', 'db-20261230_0100', 'one', 'nothing*', ok=False)
run('get', 'db-20200101_0000', 'one', ok=False)
os.chdir('..')
assert run('used') == [str(5 + 7 + 5 + 5 + 5)]
S['damage'] = True; run('put', 'db-20261231_0100', 'one', ok=False); S['damage'] = False
assert 'db-20261231_0100' not in run('tags')                      # half stored: nobody sees it as a backup
run('tidy'); assert not [f for f in S['files'].values() if f['name'].startswith('making')]
run('drop', 'db-20261228_0100'); assert run('tags') == ['db-20261229_0100', 'db-20261230_0100']
run('put', 'files-20261230_0200', 'one'); assert run('tags', 'files') == ['files-20261230_0200']
assert run('tags') == ['db-20261229_0100', 'db-20261230_0100']  # a copy of the uploaded files is no backup of the database
md5 = lambda t: hashlib.md5(t.encode()).hexdigest()
db = next(f['id'] for f in S['files'].values() if f['name'] == 'db-20261230_0100')
run('compare', db, md5('first'), md5('changed')); run('compare', db, md5('first'), md5('gone'), ok=False)
run('drop', "x' or name='y", ok=False)
env['DRIVE_TOKEN'] = 'wrong'; run('tags', ok=False)
print('drive.py: everything as expected')
