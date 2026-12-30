#!/usr/bin/env python3
"""Copies the files that people uploaded to MyLogistics into a folder: files-copy.py get <folder> | files-copy.py check <folder>

  get     asks the function files-copy of the app what there is, downloads every file, compares it, and writes list.json
  check   compares every file in the folder with list.json

The folder has the form that scripts/files-copy/restore.mjs of the app repository puts back: list.json and "current".
FILES_KEY is the key of this run (files-copy.sh). The log is PUBLIC: only numbers, never a name of a file or a link.
"""
import concurrent.futures, hashlib, json, os, re, sys, time, urllib.request

ADDRESS = os.environ.get('FILES_ADDRESS', 'https://ffbdbvfbcayxmemqddxd.supabase.co/functions/v1/files-copy')


def fail(text):
    sys.exit('::error::' + text)


def fetch(request, what):
    for n in range(4):
        time.sleep(float(os.environ.get('FILES_WAIT', '2')) * n)
        try:
            with urllib.request.urlopen(request, timeout=300) as r:
                return r.read()
        except OSError:  # its text could show a link
            pass
    fail(what)


def ask(question):
    body = json.dumps({'key': os.environ['FILES_KEY'], **question}).encode()
    answer = json.loads(fetch(urllib.request.Request(ADDRESS, body, {'Content-Type': 'application/json'}), 'The app did not give the list of the uploaded files'))
    if answer.get('ok') is not True:
        fail('The app did not accept the question about the uploaded files')
    return answer


def save(folder, f):
    if not f.get('url'):
        fail('Supabase lists a file but does not give it')
    data = fetch(f['url'], 'A file could not be downloaded')
    if len(data) != f['size'] or (f.get('md5') and hashlib.md5(data).hexdigest() != f['md5']):
        fail('A file is not what Supabase has')
    ending = re.search(r'\.[A-Za-z0-9]{1,8}$', f['path'])
    place = hashlib.sha256(f"{f['bucket']}/{f['path']}".encode()).hexdigest()[:32] + (ending[0] if ending else '')
    with open(os.path.join(folder, 'current', place), 'wb') as out:
        out.write(data)
    return {**{k: f.get(k) for k in ('bucket', 'path', 'version', 'type', 'size')}, 'sha256': hashlib.sha256(data).hexdigest(), 'place': place}


def get(folder):
    os.makedirs(os.path.join(folder, 'current'))
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        files = list(pool.map(lambda f: save(folder, f), ask({})['files']))
    with open(os.path.join(folder, 'list.json'), 'w', encoding='utf-8') as out:
        json.dump({'made': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), 'files': files}, out, ensure_ascii=False)


def check(folder):
    with open(os.path.join(folder, 'list.json'), encoding='utf-8') as f:
        files = json.load(f)['files']
    for f in files:
        with open(os.path.join(folder, 'current', f['place']), 'rb') as data:
            if hashlib.sha256(data.read()).hexdigest() != f['sha256']:
                fail('A file in the copy is not what was copied')
    if os.environ.get('FILES_KEY'):
        ask({'done': {'files': len(files), 'bytes': sum(f['size'] for f in files)}})
    print(f"::notice title=Uploaded files stored::{len(files)} files, {sum(f['size'] for f in files) / 1048576:.1f} MB, encrypted, read back and compared")


if __name__ == '__main__':
    if len(sys.argv) != 3 or sys.argv[1] not in ('get', 'check'):
        sys.exit(__doc__)
    {'get': get, 'check': check}[sys.argv[1]](sys.argv[2])
