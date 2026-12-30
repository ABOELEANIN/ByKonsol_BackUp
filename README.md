# ByKonsol_BackUp

Nightly encrypted backup of the database. The files are in Google Drive, in the shared drive "MyLogistics backups", which only the
organization can open. This repository holds the jobs and is public: never commit or upload a backup here.

- **When:** every night between 00:23 and 05:23 UTC (the first try that GitHub starts), and with "Run workflow" on the Actions tab.
- **Where:** each backup is a folder `db-<date>_<time>` in the shared drive with an encrypted file (AES-256). Every backup is downloaded
  again, decrypted and read to the end before the run counts as good.
- **How long:** 14 days, and the first backup of each month for a year.
- **Space:** from 40 GB on the owner gets an e-mail, at most one a week.
- **Uploaded files:** once a day `files-copy.sh` stores what people uploaded in the app, encrypted, in a folder `files-<date>_<time>`, for 30 days.
  Its key lives as long as the run. The app repository says how to put the files back (`scripts/files-copy/restore.mjs`).
- **Secrets it needs:** listed at the top of `.github/workflows/db-backup.yml`.
- **Access to Google Drive:** no key and no password. Google trusts the workflows on `main` of this repository (`google-setup.sh`, run once);
  `drive.json` says where the files go; `drive.py` is the tool, `python3 drive-test.py` tries it.

Open a backup: `openssl enc -d -aes-256-cbc -pbkdf2 -iter 2000000 -in <file>.tgz.enc | tar -xz`
(it asks for the passphrase), then restore `full.dump` with `pg_restore --no-owner --no-privileges` into an empty PostgreSQL 17 database,
never over the live one. `restore-check.sh` does that and compares the result with the backup.

**Between two backups:** `.github/workflows/db-changes.yml` asks every ten minutes which tables were written to since the backup,
and adds an encrypted file with these tables and the new lines of the history to the folder of the backup, all read at one single
moment. GitHub starts scheduled runs late or drops them, so each run starts the next one after ten minutes: that needs the wait timer
of 10 minutes on the environment `ten-minutes` (Settings, Environments). Look at the times of the files to know how much could be lost. After a
change of the structure a full backup starts by itself. `changes-apply.sh` brings a restored backup forward with the newest file and
compares the contents of every table with the original.

**Practice:** `.github/workflows/restore-drill.yml` does all of it once a month in a database that is thrown away, and says how
long it took. It can be started by hand on the Actions tab.

## Database changes

`.github/workflows/db-change.yml` applies merged migrations of [ByKonsol](https://github.com/ABOELEANIN/ByKonsol) to the live
database with the same `SUPABASE_DB_URL`. Only the owner's account can start it. How: `docs/deploy-lanes.md` in that repository.
