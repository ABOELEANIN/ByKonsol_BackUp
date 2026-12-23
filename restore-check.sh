#!/usr/bin/env bash
# Restores one opened backup into an empty PostgreSQL 17 and compares it with the backup, table by table and row by row.
# Usage: restore-check.sh <folder with full.dump and toc.txt> <empty database>   (PG* variables: a throw-away server)
# The log is PUBLIC: only numbers and names of tables, never contents and never the text of an error.
set -euo pipefail
cd "$1"
DB=$2
BIN=${BIN:-/usr/lib/postgresql/17/bin}
case "${PGHOST:-}" in localhost | 127.0.0.1) ;; *) echo "Refusing: not a throw-away server on this machine"; exit 2 ;; esac
sql() { "$BIN/psql" -X -At -d "$DB" "$@" 2> sql_errors.txt || { echo "::error::A question to the restored database failed"; exit 1; }; }

# What Supabase brings itself: a new project already has it, a plain PostgreSQL does not.
PLATFORM="cron net vault realtime graphql graphql_public pgbouncer extensions pgsodium supabase_functions"
skip() { grep -vE "^($(tr ' ' '|' <<< "$PLATFORM"))\." || true; }

for r in anon authenticated service_role authenticator supabase_admin supabase_auth_admin supabase_storage_admin dashboard_user; do
  sql -q -c "do \$\$ begin create role $r; exception when duplicate_object then null; end \$\$" > /dev/null
done

# Parts of the platform fail here and that is expected, so the comparison below decides, not this exit code.
"$BIN/pg_restore" -d "$DB" --no-owner --no-privileges -j 4 full.dump 2> restore_errors.txt || true
echo "Parts that a plain PostgreSQL refused: $(grep -c 'error:' restore_errors.txt || true)"

# Rows in the file: counted between COPY and \. of every table
"$BIN/pg_restore" --data-only -f - full.dump 2> /dev/null \
  | awk '/^COPY / && !on { t = $2; gsub(/"/, "", t); n = 0; on = 1; next } on && /^\\\.$/ { print t "|" n; on = 0; next } on { n++ }' \
  | skip | sort > in_backup.txt
# Rows in the restored database, counted one by one
sql -c "select format('select %L || count(*) from %s;', n.nspname || '.' || c.relname || '|', c.oid::regclass)
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where c.relkind = 'r' and n.nspname <> 'information_schema' and n.nspname !~ '^pg_'" > count.sql
sql -f count.sql | skip | sort > restored.txt

rows() { awk -F'|' '{ s += $2 } END { print s + 0 }' "$1"; }
# "123; 1255 456 FUNCTION schema name(args) owner"
listed() { sed -nE "s/^[0-9]+; [0-9]+ [0-9]+ $1 ([^ ]+) .*/\1./p" toc.txt | skip | wc -l; }
own="n.nspname not in ('information_schema', '$(sed "s/ /', '/g" <<< "$PLATFORM")') and n.nspname !~ '^pg_'"
functions=$(sql -c "select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where $own and p.prokind = 'f'
  and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')")
policies=$(sql -c "select count(*) from pg_policy p join pg_class c on c.oid = p.polrelid join pg_namespace n on n.oid = c.relnamespace where $own")

{
  echo "| | In the backup | Restored |"
  echo "| --- | ---: | ---: |"
  echo "| Tables | $(wc -l < in_backup.txt) | $(join -t'|' in_backup.txt restored.txt | wc -l) |"
  echo "| Rows | $(rows in_backup.txt) | $(join -t'|' -o 2.1,2.2 in_backup.txt restored.txt | awk -F'|' '{ s += $2 } END { print s + 0 }') |"
  echo "| Functions | $(listed FUNCTION) | $functions |"
  echo "| Access rules | $(listed POLICY) | $policies |"
} | tee result.md

[ "$(wc -l < in_backup.txt)" -ge "${MIN_TABLES:-150}" ] || { echo "::error::Too few tables in the backup"; exit 1; }
if ! comm -23 in_backup.txt restored.txt | cut -d'|' -f1 > different.txt || [ -s different.txt ]; then
  echo "::error::Not the same number of rows, or missing: $(head -20 different.txt | tr '\n' ' ')"
  exit 1
fi
[ "$functions" -ge "$(listed FUNCTION)" ] || { echo "::error::Functions are missing"; exit 1; }
[ "$policies" -ge "$(listed POLICY)" ] || { echo "::error::Access rules are missing"; exit 1; }
echo "Every table, row, function and access rule of the backup is in the restored database."
