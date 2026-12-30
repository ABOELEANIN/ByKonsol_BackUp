#!/usr/bin/env python3
"""Keeps the encrypted backups in a shared drive of Google Drive: one folder per full backup, named db-YYYYMMDD_HHMM,
and one per copy of the uploaded files, named files-YYYYMMDD_HHMM.

  drive.py tags [files]              the names of all backups (or of the copies of the uploaded files), oldest first
  drive.py files <tag>               the names of the files of one backup
  drive.py put <tag> <file>...       stores files; a new backup gets its name only when every file is there
  drive.py get <tag> <pattern>...    downloads the files that match into the current folder
  drive.py drop <tag>                removes one backup for good
  drive.py tidy                      removes what was left half stored more than a day ago
  drive.py compare <id> <md5>...     is there a file with each of these fingerprints in this folder and the folders in it?
  drive.py used                      bytes used by everything in the shared drive

There is no key or password: GitHub vouches for this workflow and Google answers with a pass for one hour (google-setup.sh).
drive.json holds the three addresses that this needs; they give no access. The log is PUBLIC: only codes, never an answer.
"""
import fnmatch, hashlib, json, os, re, sys, time, urllib.error, urllib.parse, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
API = os.environ.get('DRIVE_API', 'https://www.googleapis.com')
FOLDER = 'application/vnd.google-apps.folder'
TAG = re.compile(r'^(db|files)-\d{8}_\d{4}$')
CONF = {}
_pass = {'text': None, 'at': 0.0}


def fail(text):
    sys.exit('::error::' + text)


def ask(method, url, body=None, headers=None, what='Google Drive', raw=False, to=None):
    """One request, tried again when Google is busy. The text of an error is not shown."""
    headers = dict(headers or {})
    if isinstance(body, (dict, list)):
        body, headers['Content-Type'] = json.dumps(body).encode(), 'application/json'
    code = 'no answer'
    for n in range(6):
        if n:
            time.sleep(float(os.environ.get('DRIVE_WAIT', '2')) * 2 ** (n - 1))
        try:
            with urllib.request.urlopen(urllib.request.Request(url, body, headers, method=method), timeout=300) as r:
                if to:
                    md5 = hashlib.md5()
                    with open(to, 'wb') as f:
                        while part := r.read(1 << 20):
                            md5.update(part)
                            f.write(part)
                    return md5.hexdigest()
                data = r.read()
                return (r, data) if raw else (json.loads(data) if data else {})
        except urllib.error.HTTPError as e:
            code = e.code
            busy = e.code == 429 or e.code >= 500 or (e.code == 403 and b'ateLimitExceeded' in e.read())
            if not busy:
                break
        except (urllib.error.URLError, OSError):
            code = 'no answer'
    fail(f'{what} said {code}')


def key():
    """The pass of Google, renewed after 40 minutes."""
    if os.environ.get('DRIVE_TOKEN'):
        return os.environ['DRIVE_TOKEN']
    if _pass['text'] and time.time() - _pass['at'] < 2400:
        return _pass['text']
    if 'ACTIONS_ID_TOKEN_REQUEST_URL' not in os.environ:
        fail('This job may not ask GitHub to vouch for it (permission id-token: write)')
    who = '//iam.googleapis.com/' + CONF['provider']
    github = ask('GET', os.environ['ACTIONS_ID_TOKEN_REQUEST_URL'] + '&audience=' + urllib.parse.quote(who, safe=''),
                 headers={'Authorization': 'Bearer ' + os.environ['ACTIONS_ID_TOKEN_REQUEST_TOKEN']}, what='GitHub')['value']
    google = ask('POST', 'https://sts.googleapis.com/v1/token', {
        'audience': who, 'grantType': 'urn:ietf:params:oauth:grant-type:token-exchange',
        'requestedTokenType': 'urn:ietf:params:oauth:token-type:access_token',
        'scope': 'https://www.googleapis.com/auth/cloud-platform',
        'subjectTokenType': 'urn:ietf:params:oauth:token-type:jwt', 'subjectToken': github}, what='The sign-in of Google')['access_token']
    _pass['text'] = ask('POST', 'https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/' + CONF['account'] + ':generateAccessToken',
                        {'scope': ['https://www.googleapis.com/auth/drive']}, {'Authorization': 'Bearer ' + google},
                        what='The backup account of Google')['accessToken']
    _pass['at'] = time.time()
    return _pass['text']


def drive(method, path, body=None, headers=None, **more):
    query = {'supportsAllDrives': 'true', **more.pop('query', {})}
    return ask(method, f'{API}{path}?{urllib.parse.urlencode(query)}', body, {'Authorization': 'Bearer ' + key(), **(headers or {})}, **more)


def listed(q, fields='id,name'):
    out, page = [], None
    while True:
        query = {'q': q, 'corpora': 'drive', 'driveId': CONF['drive'], 'includeItemsFromAllDrives': 'true', 'pageSize': '1000',
                 'fields': f'nextPageToken,files({fields})', **({'pageToken': page} if page else {})}
        answer = drive('GET', '/drive/v3/files', query=query)
        out += answer.get('files', [])
        page = answer.get('nextPageToken')
        if not page:
            return out


def folders():
    return {f['name']: f['id'] for f in listed(f"mimeType='{FOLDER}' and '{CONF['drive']}' in parents and trashed=false") if TAG.match(f['name'])}


def inside(folder):
    return {f['name']: f for f in listed(f"'{folder}' in parents and trashed=false", 'id,name,size,md5Checksum')}


def folder_of(tag):
    if not TAG.match(tag):
        fail('This is not the name of a backup')
    return folders().get(tag)


def upload(folder, path, there):
    name, size = os.path.basename(path), os.path.getsize(path)
    with open(path, 'rb') as f:
        data = f.read()
    md5 = hashlib.md5(data).hexdigest()
    old = there.get(name)
    if old and old.get('md5Checksum') == md5:
        return
    start = {'X-Upload-Content-Type': 'application/octet-stream', 'X-Upload-Content-Length': str(size)}
    query = {'uploadType': 'resumable', 'fields': 'id,md5Checksum'}
    if old:
        r, _ = drive('PATCH', '/upload/drive/v3/files/' + old['id'], {}, start, query=query, raw=True)
    else:
        r, _ = drive('POST', '/upload/drive/v3/files', {'name': name, 'parents': [folder]}, start, query=query, raw=True)
    done = ask('PUT', r.headers['Location'], data, {'Content-Type': 'application/octet-stream'})
    if done.get('md5Checksum') != md5:
        fail('Google Drive stored another content than was sent')


def put(tag, *paths):
    folder = folder_of(tag)
    if folder:
        there = inside(folder)
        for p in paths:
            upload(folder, p, there)
        return
    # Nobody may take a half stored backup for the newest one, so the folder gets its name last.
    folder = drive('POST', '/drive/v3/files', {'name': 'making ' + tag, 'mimeType': FOLDER, 'parents': [CONF['drive']]}, query={'fields': 'id'})['id']
    for p in paths:
        upload(folder, p, {})
    drive('PATCH', '/drive/v3/files/' + folder, {'name': tag})


def get(tag, *patterns):
    # A list can lag a moment behind what was stored a second ago.
    for n in range(5):
        if n:
            time.sleep(float(os.environ.get('DRIVE_WAIT', '2')) * n)
        folder = folder_of(tag)
        there = inside(folder) if folder else {}
        found = [f for name, f in there.items() if any(fnmatch.fnmatchcase(name, p) for p in patterns)]
        if found and all(any(fnmatch.fnmatchcase(name, p) for name in there) for p in patterns):
            break
    else:
        fail('The file is not in Google Drive')
    for f in found:
        if os.path.basename(f['name']) != f['name']:
            fail('A file in Google Drive has a name that is not allowed')
        md5 = drive('GET', '/drive/v3/files/' + f['id'], query={'alt': 'media'}, to=f['name'])
        if md5 != f['md5Checksum']:
            fail('A file arrived damaged from Google Drive')


def drop(tag):
    folder = folder_of(tag)
    if folder:
        drive('DELETE', '/drive/v3/files/' + folder)


def tidy():
    day = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time() - 86400))
    for f in listed(f"mimeType='{FOLDER}' and '{CONF['drive']}' in parents and name contains 'making' and createdTime < '{day}'"):
        if TAG.match(f['name'].removeprefix('making ')) and f['name'].startswith('making '):
            drive('DELETE', '/drive/v3/files/' + f['id'])


def compare(folder, *wanted):
    if not re.fullmatch(r'[\w-]+', folder) or not all(re.fullmatch('[0-9a-f]{32}', w) for w in wanted):
        fail('This is not the id of a folder with a list of fingerprints')
    there, todo = [], [folder]
    while todo:
        for f in listed(f"'{todo.pop()}' in parents and trashed=false", 'id,mimeType,md5Checksum'):
            if f.get('mimeType') == FOLDER:
                todo.append(f['id'])
            else:
                there.append(f.get('md5Checksum'))
    missing = [w for w in wanted if w not in there]
    print(f'::notice title=Compared::{len(wanted) - len(missing)} of {len(wanted)} are there and the same, {len(there)} files in the folder')
    if missing or not wanted:
        fail(f'{len(missing)} files are missing or not the same')


def main(args):
    if not args or args[0] not in ('tags', 'files', 'put', 'get', 'drop', 'tidy', 'compare', 'used'):
        sys.exit(__doc__)
    with open(os.environ.get('DRIVE_CONF', os.path.join(HERE, 'drive.json'))) as f:
        CONF.update(json.load(f))
    what, rest = args[0], args[1:]
    if what == 'tags':
        print(*sorted(t for t in folders() if t.startswith((rest[0] if rest else 'db') + '-')), sep='\n')
    elif what == 'files':
        folder = folder_of(rest[0])
        print(*sorted(inside(folder) if folder else []), sep='\n')
    elif what == 'used':
        print(sum(int(f.get('size', 0)) for f in listed(f"mimeType!='{FOLDER}'", 'size')))
    else:
        {'put': put, 'get': get, 'drop': drop, 'tidy': tidy, 'compare': compare}[what](*rest)


if __name__ == '__main__':
    main(sys.argv[1:])
