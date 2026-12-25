-- Writes one question for every link between two tables: how many lines point to something that is not there?
select format('select %L || count(*) from %s c where %s and not exists (select 1 from %s p where %s);',
    c.conrelid::regclass || ' ' || c.conname || '|', c.conrelid::regclass,
    string_agg(format('c.%I is not null', a.attname), ' and '), c.confrelid::regclass, string_agg(format('p.%I = c.%I', f.attname, a.attname), ' and '))
  from pg_constraint c cross join lateral unnest(c.conkey, c.confkey) k(a, f)
  join pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.a join pg_attribute f on f.attrelid = c.confrelid and f.attnum = k.f
  where c.contype = 'f' and c.conparentid = 0 and c.connamespace::regnamespace::text !~ '^(pg_|cron|net|vault|realtime)'
  group by c.oid, c.conname, c.conrelid, c.confrelid order by 1;
