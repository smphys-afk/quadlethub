-- pg-rowcounts.sql: exact row count of every table in schema public, one "table|count" line each,
-- sorted bytewise. Run before and after a dump/restore and compare (QuadletHub guide: Updates and backups):
--   podman exec -i <app>-db psql -U <user> -d <db> -At < pg-rowcounts.sql > counts.txt
SELECT table_name || '|' ||
       (xpath('/row/c/text()',
              query_to_xml(format('SELECT count(*) AS c FROM %I.%I', table_schema, table_name), false, true, '')))[1]::text
FROM information_schema.tables
WHERE table_schema = 'public' AND table_type = 'BASE TABLE'
ORDER BY table_name COLLATE "C";
