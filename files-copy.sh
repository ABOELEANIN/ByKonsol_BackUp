#!/usr/bin/env bash
# Once a day: the files that people uploaded to MyLogistics, encrypted, to Google Drive (called by db-backup.yml).
# Needs DB (address of the database), PASS (passphrase), ITER and PG.
set -euo pipefail
umask 077
HERE=$(cd "$(dirname "$0")" && pwd)
since=$(date -u -d '20 hours ago' +%Y%m%d_%H%M)
last=$(python3 "$HERE/drive.py" tags files | tail -1)
if [[ "${last#files-}" > "$since" ]]; then echo "The copy ${last#files-} is less than 20 hours old, nothing to do"; exit 0; fi

# The key lives as long as this run: the database gets its fingerprint now and forgets it at the end.
FILES_KEY=$(openssl rand -hex 32)
echo "::add-mask::$FILES_KEY"
export FILES_KEY
known() {
  "$PG/psql" "$DB" -X -q -v ON_ERROR_STOP=1 -v h="$1" > /dev/null 2>&1 << 'SQL' || { echo "::error::The database did not take the key of the uploaded files"; exit 1; }
insert into audit.files_copy (key_hash) values (:'h') on conflict (only_one) do update set key_hash = excluded.key_hash;
SQL
}
known "$(printf %s "$FILES_KEY" | sha256sum | cut -d' ' -f1)"
trap 'known "$(openssl rand -hex 32)"; rm -rf "$W"' EXIT
W=$(mktemp -d)
D=$(date -u +%Y%m%d_%H%M)
F="files_$D.tgz.enc"
cd "$W"
python3 "$HERE/files-copy.py" get "$D"
tar -cz "$D" | openssl enc -aes-256-cbc -pbkdf2 -iter "$ITER" -salt -pass env:PASS -out "$F"
rm -rf "$D"
python3 "$HERE/drive.py" put "files-$D" "$F"
rm "$F"
# Read back: a file that does not open is no copy.
python3 "$HERE/drive.py" get "files-$D" "$F"
openssl enc -d -aes-256-cbc -pbkdf2 -iter "$ITER" -pass env:PASS -in "$F" | tar -xz
python3 "$HERE/files-copy.py" check "$D"

# 30 days of copies.
limit=$(date -u -d '30 days ago' +%Y%m%d_%H%M)
python3 "$HERE/drive.py" tags files | while read -r tag; do
  if [[ "${tag#files-}" < "$limit" ]]; then python3 "$HERE/drive.py" drop "$tag" < /dev/null; fi
done
