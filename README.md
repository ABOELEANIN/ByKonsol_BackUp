# ByKonsol_BackUp

Runs the nightly database backup. This repository is public, so it holds the job only: never commit a dump,
an address or a passphrase here.

- **When:** every night at 00:30 UTC, and with "Run workflow" on the Actions tab.
- **Where the backup goes:** an encrypted file (AES-256) in a release of a separate private repository. Every backup is
  downloaded again, decrypted and read to the end before the run counts as good.
- **How long:** 14 days, and the first backup of each month for a year.
- **Secrets it needs:** listed at the top of `.github/workflows/db-backup.yml`.

Open a backup: `openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in <file>.tgz.enc | tar -xz`
(it asks for the passphrase), then restore `full.dump` with `pg_restore` into an empty PostgreSQL 17 database,
never over the live one.
