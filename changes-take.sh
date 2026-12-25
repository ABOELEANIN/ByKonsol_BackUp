#!/usr/bin/env bash
# Copies what changed in the database since the last full backup: every table that was written to since then, complete, and the
# new lines of the history. All of it is read at one single moment. Read only.
# Usage: changes-take.sh base <folder>             what a full backup must remember; run it just before the dump
#        changes-take.sh take <base folder> <folder>
# Needs DB (address). The log is PUBLIC: only numbers, never contents, an address or the text of an error.
# Exit 3: the structure is another one than in the backup, so a new full backup is needed first.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
PG=${PG:-/usr/lib/postgresql/17/bin}
# What Supabase keeps for itself, and what the app makes again by itself: queues, temporary answers, run history.
PLATFORM='^(pg_|information_schema$|cron$|net$|vault$|realtime$|graphql|pgbouncer$|extensions$|pgsodium$|supabase_functions$|supabase_migrations$)'
AGAIN='^(public\.(cache_.*|aim_learn_queue|app_doc_watch_job|app_doc_watch_state)|audit\.(schema_fingerprint|change_log.*))$'
HISTORY_STEP=5000 # a line can get its number before the backup and be saved after it
sql() { "$PG/psql" "$DB" -X -At -v ON_ERROR_STOP=1 "$@" 2> /dev/null || { echo "::error::The database did not answer a question" >&2; exit 1; }; }
counters() {
  sql -c "select format('%I.%I', schemaname, relname) || '|' || n_tup_ins || '|' || n_tup_upd || '|' || n_tup_del || '|' || coalesce(pg_relation_filenode(relid), 0)
    from pg_stat_all_tables where schemaname !~ '$PLATFORM' and schemaname || '.' || relname !~ '$AGAIN'" | sort
}
# Tables and rules can also be made outside a migration (the month of the history), so columns and rules count too.
version() {
  sql -c "select (select max(version) from supabase_migrations.schema_migrations) || '|' || md5(string_agg(n.nspname || '.' || c.relname || '.' || a.attname || a.atttypid::regtype, ',' order by n.nspname, c.relname, a.attnum))
      || '|' || (select md5(string_agg(k.conrelid::regclass || k.conname || pg_get_constraintdef(k.oid), ',' order by k.conrelid::regclass::text, k.conname))
        from pg_constraint k join pg_namespace m on m.oid = k.connamespace where m.nspname !~ '$PLATFORM')
    from pg_attribute a join pg_class c on c.oid = a.attrelid join pg_namespace n on n.oid = c.relnamespace
    where c.relkind in ('r', 'p') and a.attnum > 0 and not a.attisdropped and n.nspname !~ '$PLATFORM'"
}

if [ "$1" = base ]; then
  mkdir -p "$2"
  version > "$2/version.txt"
  sql -c "select greatest(coalesce(max(id), 0) - $HISTORY_STEP, 0) from audit.change_log" > "$2/history_from.txt"
  counters > "$2/counters.txt"
  exit 0
fi

base=$(cd "$2" && pwd)
mkdir -p "$3" && cd "$3"
[ "$(version)" = "$(cat "$base/version.txt")" ] || { echo "The structure changed since the last full backup"; exit 3; }
counters > now.txt
comm -13 "$base/counters.txt" now.txt | cut -d'|' -f1 > tables.txt
rm now.txt
cp "$base/version.txt" .
from=$(cat "$base/history_from.txt")
[[ "$from" =~ ^[0-9]+$ ]]
args=(--data-only -Fc --no-owner)
while read -r t; do args+=(--table="$t"); done < tables.txt
printf '%q ' "${args[@]}" > args.txt
sql -f "$HERE/links.sql" > links_ask.sql
{
  cat << SQL
\set ON_ERROR_STOP on
set datestyle = 'ISO, MDY'; set timezone = 'UTC'; set intervalstyle = 'postgres'; set extra_float_digits = 1; set bytea_output = 'hex';
begin isolation level repeatable read read only;
select pg_export_snapshot() as snap \gset
\setenv SNAPSHOT :snap
\o moment.txt
select to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
\o sequences.sql
select format('select pg_catalog.setval(%L, %s, true);', format('%I.%I', schemaname, sequencename), last_value)
  from pg_sequences where last_value is not null and schemaname !~ '$PLATFORM' order by 1;
\o fingerprints.txt
SQL
  # Rows and a fingerprint of the contents of each copied table: the drill compares both.
  while read -r t; do
    echo "select '$t|' || count(*) || '|' || coalesce(sum(hashtextextended(t::text, 0)::numeric), 0) from $t t;"
  done < tables.txt
  echo "select 'audit.change_log|' || count(*) || '|' || coalesce(sum(hashtextextended(t::text, 0)::numeric), 0) from audit.change_log t where id > $from;"
  echo '\o links.txt'
  cat links_ask.sql
  echo '\o'
  echo "\\copy (select * from audit.change_log where id > $from) to 'history.copy'"
  if [ -s tables.txt ]; then
    cat << 'SQL'
\! eval "\"$PG/pg_dump\" \"\$DB\" --snapshot=\"\$SNAPSHOT\" $(cat args.txt) -f tables.dump" 2> /dev/null || touch failed
SQL
  fi
  echo 'commit;'
} > take.sql
export PG DB
sql -q -f take.sql > /dev/null
rm -f take.sql args.txt links_ask.sql
[ ! -e failed ] && { [ ! -s tables.txt ] || [ -s tables.dump ]; } || { echo "::error::The changed tables could not be copied"; exit 1; }
echo "$from" > history_from.txt
echo "$(wc -l < tables.txt) tables and $(wc -l < history.copy) lines of the history changed since the backup"
