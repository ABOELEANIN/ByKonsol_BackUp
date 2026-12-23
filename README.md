# ByKonsol_BackUp

Nightly encrypted backup of the database. This repository is public: anyone can download the files, and only the
passphrase protects them. Never commit or upload anything here that is not encrypted.

- **When:** every night between 00:23 and 05:23 UTC (the first try that GitHub starts), and with "Run workflow" on the Actions tab.
- **Where:** each backup is a release with an encrypted file (AES-256). Every backup is downloaded again, decrypted and
  read to the end before the run counts as good.
- **How long:** 14 days, and the first backup of each month for a year.
- **Secrets it needs:** listed at the top of `.github/workflows/db-backup.yml`.

Open a backup: `openssl enc -d -aes-256-cbc -pbkdf2 -iter 2000000 -in <file>.tgz.enc | tar -xz`
(it asks for the passphrase), then restore `full.dump` with `pg_restore --no-owner --no-privileges` into an empty PostgreSQL 17 database,
never over the live one. `restore-check.sh` does that and compares the result with the backup.

**Practice:** `.github/workflows/restore-drill.yml` does all of it once a month in a database that is thrown away, and says how
long it took. It can be started by hand on the Actions tab.

## Database changes

`.github/workflows/db-change.yml` applies merged migrations of [ByKonsol](https://github.com/ABOELEANIN/ByKonsol) to the live
database with the same `SUPABASE_DB_URL`. Only the owner's account can start it. How: `docs/deploy-lanes.md` in that repository.
