#!/usr/bin/env bash
# Brings a restored backup forward to the moment of a copy of the changes (changes-take.sh), and proves it:
# every copied table has the same rows and the same contents, and no line points to something that is not there.
# Usage: changes-apply.sh <folder of the changes> <restored database>   (PG* variables: the server)
# All or nothing: one transaction. The log is PUBLIC: only numbers and names of tables.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$1"
DB=$2
BIN=${BIN:-/usr/lib/postgresql/17/bin}
sql() { PGOPTIONS='-c session_replication_role=replica' "$BIN/psql" -X -At -v ON_ERROR_STOP=1 -d "$DB" "$@" 2> sql_errors.txt || { echo "::error::A step on the restored database failed" >&2; exit 1; }; }
from=$(cat history_from.txt)
[[ "$from" =~ ^[0-9]+$ ]]

# A rule that holds for new rows only (NOT VALID) would refuse the older rows: it rests as well, as in a full restore.
rules="from pg_constraint where contype = 'c' and not convalidated and conparentid = 0 order by 1"
sql -c "select format('alter table %s drop constraint %I;', conrelid::regclass, conname) $rules" > rules_off.sql
sql -c "select format('alter table %s add constraint %I %s;', conrelid::regclass, conname, pg_get_constraintdef(oid)) $rules" > rules_on.sql

# replica: triggers rest, so that nothing is counted, written or sent a second time while the rows are put in
{
  echo 'begin;'
  cat rules_off.sql
  while read -r t; do echo "delete from $t;"; done < tables.txt
  [ ! -s tables.txt ] || "$BIN/pg_restore" --data-only --no-owner -f - tables.dump
  echo "delete from audit.change_log where id > $from;"
  echo "\\copy audit.change_log from 'history.copy'"
  cat sequences.sql rules_on.sql
  echo 'commit;'
} > apply.sql
sql -q -f apply.sql > /dev/null

{
  echo "set datestyle = 'ISO, MDY'; set timezone = 'UTC'; set intervalstyle = 'postgres'; set extra_float_digits = 1; set bytea_output = 'hex';"
  while read -r t; do
    echo "select '$t|' || count(*) || '|' || coalesce(sum(hashtextextended(t::text, 0)::numeric), 0) from $t t;"
  done < tables.txt
  echo "select 'audit.change_log|' || count(*) || '|' || coalesce(sum(hashtextextended(t::text, 0)::numeric), 0) from audit.change_log t where id > $from;"
} > check.sql
sql -q -f check.sql > restored_fingerprints.txt
if ! diff <(sort fingerprints.txt) <(sort restored_fingerprints.txt) > different.txt; then
  echo "::error::Not the same contents: $(sed -nE 's/^[<>] ([^|]+)\|.*/\1/p' different.txt | sort -u | head -20 | tr '\n' ' ')"
  exit 1
fi

# Every link between tables is asked again, because the triggers that watch it were resting. The answers of the original came along.
sql -f "$HERE/links.sql" > links_ask.sql
sql -f links_ask.sql > restored_links.txt
lost=$(comm -13 <(sort links.txt) <(sort restored_links.txt))
[ -z "$lost" ] || { echo "::error::Lines that point to nothing: $(head -20 <<< "$lost" | tr '\n' ' ')"; exit 1; }
{
  echo "| Changes since the backup | |"
  echo "| --- | ---: |"
  echo "| Moment of the copy (UTC) | $(cat moment.txt) |"
  echo "| Tables brought forward, contents compared | $(wc -l < tables.txt) |"
  echo "| Lines of the history | $(wc -l < history.copy) |"
  echo "| Links between tables asked again, the same as in the original | $(wc -l < restored_links.txt) |"
} | tee result.md
