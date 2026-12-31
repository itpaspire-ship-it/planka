# Move data from MSSQL to the original Planka on Postgres

Target: [plankanban/planka](https://github.com/plankanban/planka) **v2.3.1**.

Rehearse on a copy of your data first.

**Not moved:** card start dates (the original has no such column), and sessions and trusted devices
(users sign in again). The export lists anything else it leaves out.

## 1. Export the data (DML)

The MSSQL upgrade scripts in `database/mssql/upgrade` must have run. Stop Planka so that nothing
changes during the export. Then, with the same `server/.env` the app uses:

```bash
cd server
npm ci
npm run db:export-for-postgres -- /absolute/path/to/export
```

The folder must be empty or not exist. It gets one SQL file per table, plus `000_check.sql` and
`999_verify.sql`.

**The files contain password hashes, tokens and the SMTP password.** Keep them private and delete
them after the move.

## 2. Create the tables (DDL)

Start the original v2.3.1 once against an empty Postgres database, with `DEFAULT_ADMIN_EMAIL`
unset. It creates the tables itself. Then stop it, keeping Postgres running.

The MSSQL scripts in `database/mssql/ddl` do not work on Postgres. If someone needs the Postgres
DDL as a file, generate it with `export-ddl.sh` (usage is at the top of the script).

## 3. Load the data

```bash
for f in /absolute/path/to/export/*.sql; do
  psql "postgresql://user:password@host:5432/planka" -f "$f" || break
done
```

On Windows PowerShell:

```powershell
foreach ($f in Get-ChildItem C:\path\to\export\*.sql | Sort-Object Name) {
  psql "postgresql://user:password@host:5432/planka" -f $f.FullName
  if ($LASTEXITCODE -ne 0) { break }
}
```

It stops at the first error. Each file is one transaction and skips rows that are already there, so
after fixing the problem you can run the loop again. Do this before starting Planka again.

## 4. Move the uploaded files

Attachments, avatars and background images are not in the database. Copy `server/data` (or the
`data` volume) to the new setup, writable by user ID 1000. With S3, use the same bucket.

## 5. Check

Start Planka, sign in, open a board and download an attachment.
