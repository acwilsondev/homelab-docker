# Restoring from the off-site backup, and pruning it

The weekly job described in the [backup README](../k8s/pi5/backup/README.md#off-site-copy-weekly)
copies the newest nightly snapshot into a restic repository in a Google Cloud
Storage bucket, at `gs:<bucket>:/pi5`. Use it when the local backup is gone
too (disk failed, Pi lost). For anything the local repository can still give
back, use the [normal restore guide](pi5-backup-restore.md): it is free and
faster.

Replace `<bucket>` and `<project>` with the real names (they are in
`/etc/pi5-backup/offsite.env` on pi5, and in your password manager notes).

> **Never touch the other folders in the bucket**: `anarchy-pizza/` and
> `aaron-laptop-backup/` are separate restic repositories. Every command here
> names `/pi5` explicitly. Check it twice before pressing Enter.

## Cost of reading

Coldline charges to read. Rough numbers, check the current price list:
retrieval about $0.02 per GB and download to the internet about $0.12 per GB.
So **a few files cost cents; the whole 45 GiB is about $1 of retrieval plus
about $5 of download.** Reading is billed per pack that restic has to fetch, not
per file, so a restore of a folder can pull more than its size. Do not run
`restic check --read-data`, `rebuild-index` or `prune` against the bucket on a
whim: each reads a lot.

## 0. Set up the shell

On pi5 (the key in `/root/.config/pi5-backup/gcs-key.json` can read), or on a
new machine after putting the key and the repository password
(`/root/.restic-password`, and the copy in your password manager) in place:

```bash
sudo -i
set -a; . /etc/pi5-backup/offsite.env; set +a   # or set OFFSITE_BUCKET and OFFSITE_PROJECT by hand
export GOOGLE_APPLICATION_CREDENTIALS=/root/.config/pi5-backup/gcs-key.json
export GOOGLE_PROJECT_ID=$OFFSITE_PROJECT
export RESTIC_REPOSITORY=gs:$OFFSITE_BUCKET:/pi5
export RESTIC_PASSWORD_FILE=/root/.restic-password
export RESTIC_CACHE_DIR=/mnt/storage/backups/cache-offsite
export TMPDIR=/mnt/storage/backups/tmp
restic snapshots --no-lock
```

If the key is lost with the machine, an admin makes a new one
([runbook 8.2](pi5-migration-runbook.md#82-the-key-created-straight-onto-pi5)),
or you use your own admin login (`gcloud auth application-default login`
instead of the key file).

The shell above uses `--no-lock` on listing commands to avoid writing; `restore`
may take a shared lock, which the key is allowed to create and delete.

## 1. Browse

```bash
restic ls --no-lock latest /mnt/storage/share | head
restic ls --no-lock latest /mnt/storage/backups/staging
```

## 2. A few files

Restore into a scratch folder, never over live data. The full original path
lands below the target.

```bash
mkdir -p /mnt/storage/restore
restic restore latest --target /mnt/storage/restore \
  --include /mnt/storage/share/some/folder/file.txt
ls -l /mnt/storage/restore/mnt/storage/share/some/folder/
```

Databases and secrets are under `/mnt/storage/backups/staging` as described
in the [restore guide](pi5-backup-restore.md); the same `--include` paths work.
Delete `/mnt/storage/restore` afterwards (it can hold every secret in the
cluster).

## 3. A whole disk

On a rebuilt pi5 with an empty, mounted `/mnt/storage` (runbook
[section 1](pi5-migration-runbook.md#1-bootstrap-pi5)), with the key and
password in place and `apt-get install -y restic`:

```bash
restic restore latest --target /mnt/storage/restore
```

This downloads everything (about 45 GiB: roughly $6 and hours on Wi-Fi; wired
is much faster). Leave `--limit-download` off unless Wi-Fi must stay usable
(`--limit-download 3000` is KiB/s). Then put volumes, books and databases back
from the scratch folder exactly as in
[section 5 of the restore guide](pi5-backup-restore.md#5-rebuilding-the-cluster),
and rebuild the local repository by running the first nightly backup
([runbook section 7](pi5-migration-runbook.md#7-backups)). The off-site
repository is not a replacement for it: keep it as the third copy.

## 4. Prune old snapshots by hand

pi5 cannot delete anything in the bucket, by design, so snapshots pile up
(each Sunday adds one; they share data, so growth is small). Prune from a PC
**with an admin Google login, a few times a year at most**:

```bash
gcloud auth application-default login          # an admin account, not the pi5 key
export GOOGLE_PROJECT_ID=<project>
export RESTIC_REPOSITORY=gs:<bucket>:/pi5
export RESTIC_PASSWORD_FILE=<file holding the repository password>
unset GOOGLE_APPLICATION_CREDENTIALS
```

1. **Make sure nothing is writing.** Check `systemctl list-timers 'pi5-offsite*'`
   on pi5 so that Sunday 04:30 is not about to run (stop the timer for the
   duration: `sudo systemctl stop pi5-offsite.timer`), and that
   `systemctl is-active pi5-offsite.service` says `inactive`. Then
   `restic list locks`: it should be empty, apart from stale ones from a run
   that was cut off.
2. Remove stale locks: `restic unlock` (only locks that have gone stale; add
   `--remove-all` only if you are sure nothing is running).
3. See what would go: `restic forget --host pi5 --group-by host --keep-weekly 8 --keep-monthly 12 --dry-run`
4. Do it: `restic forget --host pi5 --group-by host --keep-weekly 8 --keep-monthly 12 --prune`
5. `sudo systemctl start pi5-offsite.timer` on pi5, and run
   `restic snapshots` to see what is left.

**Cost trade-off.** Coldline bills data as if kept for 90 days: deleting
anything younger still costs the rest of the 90 days, and `--prune` rewrites
packs, which reads (billed) and uploads. Pruning every few months, with
`--keep-weekly 8`, means almost everything deleted is already past 90 days, so
the cost stays at cents. Pruning often is what costs money.

## 5. Rotating the key

See [runbook 8.5](pi5-migration-runbook.md#85-rotating-the-key).
