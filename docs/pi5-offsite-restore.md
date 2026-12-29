# Restoring from the off-site backup

The nightly job described in the [backup README](../k8s/pi5/backup/README.md#off-site-copy-nightly)
copies the snapshots into a restic repository in a Google Cloud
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
So **a few files cost cents; the whole 140 GiB is about $3 of retrieval plus
about $17 of download.** Reading is billed per pack that restic has to fetch, not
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
([setup guide 4.2](pi5-setup.md#42-the-key-created-straight-onto-pi5)),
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

On a rebuilt pi5 with an empty, mounted `/mnt/storage` (setup guide,
[section 1](pi5-setup.md#1-bootstrap-pi5)), with the key and
password in place and `apt-get install -y restic`:

```bash
restic restore latest --target /mnt/storage/restore
```

This downloads everything (about 140 GiB: roughly $20 and many hours on Wi-Fi;
wired is much faster). Leave `--limit-download` off unless Wi-Fi must stay usable
(`--limit-download 3000` is KiB/s). Then put volumes, books and databases back
from the scratch folder exactly as in
[section 5 of the restore guide](pi5-backup-restore.md#5-rebuilding-the-cluster),
and rebuild the local repository by running the first nightly backup
([setup guide, section 3](pi5-setup.md#3-backups)). The off-site
repository is not a replacement for it: keep it as the third copy.

## 4. If the off-site copy was deleted

The bucket keeps deleted objects for 7 days. From a PC with an admin Google
login, first stop whoever deleted them: disable the key
([setup guide 4.5](pi5-setup.md#45-rotating-the-key)). Then list what can come
back, and restore it:

```bash
gcloud storage ls --soft-deleted --recursive 'gs://<bucket>/pi5/**' | head
gcloud storage restore 'gs://<bucket>/pi5/**' --async
```

## 5. Rotating the key

See [setup guide 4.5](pi5-setup.md#45-rotating-the-key).
