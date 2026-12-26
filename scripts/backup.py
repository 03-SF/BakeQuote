"""Saves the whole backend, or puts a saved copy into a new, empty project.

  python scripts/backup.py save                       # writes backups/<date>/
  python scripts/backup.py check backups/<date>       # is the copy complete?
  python scripts/backup.py restore backups/<date>     # only into an empty project
  python scripts/backup.py compare backups/<date>     # does the project match the copy?

A copy holds the accounts, all app data and every photo. Supabase's own
backups leave the photos out. It does not hold settings, server functions or
secrets; docs/go-live.md says how to set those again. People have to sign in
again after a restore, with their old password.

A COPY HOLDS EVERYBODY'S PERSONAL DATA. Keep it on an encrypted drive only you
can open, never in this repository, in chat or in an email.

Set these three in the terminal first; they are never printed or saved:
  BACKUP_DATABASE_URL   the "Session pooler" address of the project, with password
  BACKUP_API_URL        https://<project>.supabase.co
  BACKUP_SECRET_KEY     a secret key of the project (sb_secret_...)
With --local the throwaway stack on this computer is used instead.
Needs the PostgreSQL 17 programs pg_dump and psql.
"""
import argparse
import datetime as dt
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

LOCAL = 'supabase_db_bakequote-mobile'
ACCOUNTS = ['auth.users', 'auth.identities']
TABLES = "SELECT schemaname||'.'||tablename FROM pg_tables WHERE schemaname='public' ORDER BY 1"


class Backend:
    def __init__(self, local):
        self.local = local
        if local:
            status = subprocess.run(['npx', '--yes', 'supabase@2.122.0', 'status', '-o', 'env'], capture_output=True, text=True).stdout
            self.key = re.search(r'^(?:SECRET_KEY|SERVICE_ROLE_KEY)="(.+)"$', status, re.M).group(1)
            self.url, self.env = 'http://127.0.0.1:54321', os.environ
            return
        missing = [n for n in ('BACKUP_DATABASE_URL', 'BACKUP_API_URL', 'BACKUP_SECRET_KEY') if not os.environ.get(n)]
        if missing:
            raise SystemExit('Set these first: ' + ', '.join(missing))
        self.key, self.url = os.environ['BACKUP_SECRET_KEY'], os.environ['BACKUP_API_URL'].rstrip('/')
        db = urllib.parse.urlsplit(os.environ['BACKUP_DATABASE_URL'])
        # Through the environment, so the password is not in the list of running programs.
        self.env = {**os.environ, 'PGHOST': db.hostname or '', 'PGPORT': str(db.port or 5432), 'PGSSLMODE': 'require',
                    'PGUSER': urllib.parse.unquote(db.username or ''), 'PGPASSWORD': urllib.parse.unquote(db.password or ''),
                    'PGDATABASE': db.path.lstrip('/') or 'postgres'}

    def program(self, name, *args, send=None):
        command = ['docker', 'exec', '-i', LOCAL, name, '-U', 'postgres', '-d', 'postgres', *args] if self.local else [name, *args]
        try:
            done = subprocess.run(command, input=send, capture_output=True, env=self.env)
        except FileNotFoundError:
            raise SystemExit(f'{name} is not installed. Install the PostgreSQL 17 programs.') from None
        if done.returncode:
            raise SystemExit(f'{name} stopped: ' + done.stderr.decode(errors='replace').strip()[:600])
        return done.stdout

    def query(self, sql):
        out = self.program('psql', '-At', '-F', '\t', '-v', 'ON_ERROR_STOP=1', send=sql.encode())
        return [line.split('\t') for line in out.decode().splitlines()]

    def file(self, method, bucket, name, data=None, mime=None):
        path = f'/storage/v1/object/{urllib.parse.quote(bucket)}/{urllib.parse.quote(name)}'
        headers = {'apikey': self.key, 'Authorization': 'Bearer ' + self.key, 'x-upsert': 'true', 'Cache-Control': 'max-age=3600'}
        request = urllib.request.Request(self.url + path, data=data, method=method, headers={**headers, **({'Content-Type': mime} if mime else {})})
        with urllib.request.urlopen(request, timeout=120) as response:
            return response.read()

    def state(self):
        """A fingerprint of every table and the list of files."""
        tables = [t for t, in self.query(TABLES)] + ACCOUNTS
        parts = [f"SELECT '{t}',count(*),coalesce(md5(string_agg(md5(t::text),'' ORDER BY md5(t::text))),'') FROM {t} t" for t in tables]
        rows = {}
        for row in self.query("SET timezone='UTC';\n" + ' UNION ALL '.join(parts) + ';'):
            if len(row) == 3:
                rows[row[0]] = [int(row[1]), row[2]]
        files = [r for r in self.query("SELECT bucket_id,name,coalesce(metadata->>'mimetype','') FROM storage.objects ORDER BY 1,2") if len(r) == 3]
        return rows, files

    def migrations(self):
        return [v for v, in self.query('SELECT version FROM supabase_migrations.schema_migrations ORDER BY 1')]


def digest(data):
    return hashlib.sha256(data).hexdigest()


def each(work, items):
    with ThreadPoolExecutor(8) as pool:
        return list(pool.map(work, items))


def manifest(folder):
    try:
        saved = json.loads((folder / 'manifest.json').read_text(encoding='utf-8'))
    except FileNotFoundError:
        raise SystemExit(f'{folder} is not a finished copy: manifest.json is missing.') from None
    bad = [] if digest((folder / 'data.sql').read_bytes()) == saved['data'] else ['data.sql']
    for f in saved['files']:
        path = folder / 'files' / f['bucket'] / f['name']
        if not path.is_file() or digest(path.read_bytes()) != f['sha256']:
            bad.append(f'{f["bucket"]}/{f["name"]}')
    if bad:
        raise SystemExit(f'The copy is damaged. {len(bad)} missing or changed: ' + ', '.join(bad[:5]))
    return saved


def save(backend, folder):
    folder.mkdir(parents=True)
    rows, files = backend.state()
    chosen = [arg for t in ('public.*', *ACCOUNTS) for arg in ('-t', t)]
    data = backend.program('pg_dump', '--data-only', '--no-owner', '--no-privileges', *chosen)
    (folder / 'data.sql').write_bytes(data)
    if backend.state()[0] != rows:
        print('Someone used the app during the copy. That is fine, but "compare" can show small differences.')

    def fetch(entry):
        bucket, name, mime = entry
        try:
            content = backend.file('GET', bucket, name)
        except urllib.error.HTTPError as error:
            if error.code in (400, 404):  # Deleted since the list was made.
                return None
            raise
        path = folder / 'files' / bucket / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return {'bucket': bucket, 'name': name, 'mime': mime, 'sha256': digest(content)}

    kept = [f for f in each(fetch, files) if f]
    (folder / 'manifest.json').write_text(json.dumps({
        'made': dt.datetime.now(dt.timezone.utc).isoformat(timespec='seconds'), 'migrations': backend.migrations(),
        'data': digest(data), 'tables': rows, 'files': kept}, indent=1), encoding='utf-8')
    print(f'Saved {rows["auth.users"][0]} accounts, {sum(n for n, _ in rows.values())} rows and {len(kept)} files in {folder}')
    if len(kept) < len(files):
        print(f'{len(files) - len(kept)} files were deleted while copying.')


def restore(backend, folder):
    saved = manifest(folder)
    if backend.query('SELECT count(*) FROM auth.users') != [['0']] or backend.query('SELECT count(*) FROM storage.objects') != [['0']]:
        raise SystemExit('Nothing was changed: this project already has accounts or files. Restore only into a new, empty project.')
    if backend.migrations() != saved['migrations']:
        raise SystemExit('Nothing was changed: first give the project exactly the database changes of this copy, the last one is ' + saved['migrations'][-1])
    tables = ','.join(t for t, in backend.query(TABLES))
    # No triggers, or restoring would create profiles and notifications again.
    start = f'SET session_replication_role=replica;\nTRUNCATE {tables};\n'
    backend.program('psql', '-q', '--single-transaction', '-v', 'ON_ERROR_STOP=1', send=start.encode() + (folder / 'data.sql').read_bytes())
    each(lambda f: backend.file('POST', f['bucket'], f['name'], (folder / 'files' / f['bucket'] / f['name']).read_bytes(), f['mime'] or 'application/octet-stream'), saved['files'])
    print(f'Restored the copy of {saved["made"]}.')
    return compare(backend, folder)


def compare(backend, folder):
    saved = manifest(folder)
    rows, files = backend.state()
    different = [t for t in saved['tables'] if rows.get(t) != saved['tables'][t]]
    wanted = {(f['bucket'], f['name']): f for f in saved['files']}
    here = {(b, n): mime for b, n, mime in files}
    different += [f'{b}/{n}' for b, n in wanted.keys() ^ here.keys()]
    both = [k for k in wanted if k in here]
    same = each(lambda k: digest(backend.file('GET', *k)) == wanted[k]['sha256'] and here[k] == wanted[k]['mime'], both)
    different += [f'{b}/{n}' for (b, n), ok in zip(both, same) if not ok]
    if different:
        print(f'{len(different)} differences: ' + ', '.join(different[:12]))
        return 1
    print(f'Everything matches: {len(rows)} tables and {len(files)} files.')
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('action', choices=['save', 'check', 'restore', 'compare'])
    parser.add_argument('folder', nargs='?', type=Path)
    parser.add_argument('--local', action='store_true')
    args = parser.parse_args()
    folder = args.folder or Path('backups') / dt.datetime.now().strftime('%Y-%m-%d-%H%M%S')
    if args.action == 'check':
        saved = manifest(folder)
        print(f'The copy of {saved["made"]} is complete: {len(saved["tables"])} tables, {len(saved["files"])} files.')
        return 0
    backend = Backend(args.local)
    return {'save': save, 'restore': restore, 'compare': compare}[args.action](backend, folder) or 0


if __name__ == '__main__':
    sys.exit(main())
