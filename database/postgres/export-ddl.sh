#!/usr/bin/env bash
# Writes the table creation SQL of the original Planka to a file.
#
# It runs the original's migrations on an EMPTY scratch Postgres database, then dumps the result.
# You only need this if someone has to create the tables by hand: the original app creates them
# itself when it starts.
#
# Usage: DATABASE_URL=postgresql://user:password@host:5432/scratch \
#          ./export-ddl.sh /path/to/original-planka /path/to/planka_tables.sql
# The original must be checked out at v2.3.1 with `npm ci` done in its server folder.

set -euo pipefail

if [[ $# -ne 2 || -z "${DATABASE_URL:-}" ]]; then
  echo "Usage: DATABASE_URL=... $0 /path/to/original-planka /path/to/planka_tables.sql" >&2
  exit 1
fi

planka_dir=$1
output=$2

tables=$(psql "$DATABASE_URL" -Atc "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'")
if [[ "$tables" != "0" ]]; then
  echo "The database is not empty. Use a new scratch database." >&2
  exit 1
fi

(cd "$planka_dir/server" && npm run db:migrate)

pg_dump --schema-only --no-owner "$DATABASE_URL" > "$output"

# Records which migrations have run, so the app does not try to create the tables again
pg_dump --data-only --inserts --table=migration "$DATABASE_URL" >> "$output"

echo "Wrote $output"
