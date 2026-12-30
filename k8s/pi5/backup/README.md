# pi5 nightly backup

A nightly [restic](https://restic.net) backup of pi5's data disk, to the **same
disk**. It protects against deleted files, bad upgrades and corrupted data. It
does **not** protect against the disk failing, the Pi being damaged or theft:
that is what the [off-site copy](#off-site-copy-nightly) is for.

This is not managed by Argo CD, because it needs the host disk. The files here
are installed by hand: see [section 3 of the setup guide](../../../docs/pi5-setup.md#3-backups).
To get files back, see the [restore guide](../../../docs/pi5-backup-restore.md).

| File | Installed to |
|---|---|
| `pi5-backup.sh` | `/usr/local/sbin/pi5-backup.sh` |
| `pi5-backup.service`, `pi5-backup.timer` | `/etc/systemd/system/`. Every night at 03:00 |
| `pi5-backup-check.service`, `pi5-backup-check.timer` | `/etc/systemd/system/`. Sundays at 05:00 |
| `pi5-kuma-push.sh` | `/usr/local/sbin/pi5-kuma-push.sh` |

## What a run does

1. Takes a lock, so two runs cannot overlap, and refuses to run if
   `/mnt/storage` is not mounted.
2. Rebuilds the staging folder `/mnt/storage/backups/staging` (a fixed path, so
   restic can deduplicate it) with:
   - a `sqlite3 .backup` copy of every SQLite file under the cluster volumes
     and `/mnt/storage/cluster/storage`, found by the `SQLite format 3` file
     header, not by name. Each copy must pass `PRAGMA integrity_check`.
   - a `pg_dump -Fc` of the `vikunja`, `matrix` and `pecking-order` databases.
   - all Kubernetes secrets (`kubectl get secrets -A -o json`). **This file
     holds every secret in the cluster in plain base64**: it is why the
     restic repository is encrypted and why the password matters.
3. Runs `restic backup` of the cluster volumes, `/mnt/storage/cluster/storage`
   (books), `/mnt/storage/share` and the staging folder. The live SQLite files
   and their `-wal`, `-shm` and `-journal` files are left out, since a plain
   copy of a database in use can be torn. Also left out: the raw Postgres data
   dirs `matrix-postgresql-data`, `vikunja-postgres-data` and
   `pecking-order-postgres-data` (the dumps cover them). The repository, the k3s program files, the swapfile and `lost+found`
   are never in the paths.
4. Runs `restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune`.
   A day can count as daily and weekly at once, so expect 12 to 17 restore points.

Apps keep running throughout. Any failed step stops the run with a non-zero
exit and `pi5-backup: ERROR` / `FAILED ... during: <step>` in the journal, and
**skips the pruning**, so a broken run never deletes old restore points.

`pi5-backup.sh check` (the weekly timer) runs
`restic check --read-data-subset=5%`, waiting if a backup is running.

## Where things are

| Path on pi5 | What |
|---|---|
| `/mnt/storage/backups/restic` | the repository (not in the Samba share) |
| `/mnt/storage/backups/staging` | database copies, rebuilt every run |
| `/mnt/storage/backups/cache`, `tmp` | restic's cache and temp files, kept off the SD card |
| `/mnt/storage/backups/last-success` | UTC time of the last good run |
| `/root/.restic-password` | the repository password, mode 0600 |

`/mnt/storage/backups` is `0700` root. Samba only exports `/mnt/storage/share`.

## The password

The install step generates `/root/.restic-password` once. **Copy it into your
password manager now.** Without it the repository cannot be opened, and the
backups are lost. The file is on the same disk as the backups, so it does not
help if that disk is the thing you lost.

```bash
sudo cat /root/.restic-password
```

Never commit it, and never print it in a log.

## Day to day

```bash
systemctl list-timers 'pi5-backup*'
journalctl -u pi5-backup.service -n 50 --no-pager     # last run
sudo systemctl start pi5-backup.service               # run now (blocks until done)
sudo cat /mnt/storage/backups/last-success
sudo -i restic -r /mnt/storage/backups/restic -p /root/.restic-password snapshots
```

A failed run shows as `failed` in `systemctl --failed`, and its monitor in Uptime
Kuma goes down. `pi5-kuma-push.sh` sends the result of all three jobs; setup is in
[section 5 of the setup guide](../../../docs/pi5-setup.md#5-backup-alerts).

## Adding an app

- A new volume is backed up as files automatically, and its SQLite files are
  copied by the header scan.
- A new volume you do **not** want (a cache): add its `<namespace>_<claim>` to
  `SKIP_VOLUMES` in `pi5-backup.sh`.
- A database whose virtual table the stock `sqlite3` cannot load (Calibre's
  full-text tables: `no such tokenizer`) cannot be checked with
  `integrity_check`. The run warns, and checks that the copy is a whole SQLite
  file instead. Any other check failure stops the run.
- A new Postgres: add `<namespace>/<deployment>` to `POSTGRES`.

Navidrome needs no change: its database volume is picked up automatically, and
its music is in `/mnt/storage/share`.

## Off-site copy (nightly)

Every night at 04:30 `pi5-offsite.sh` copies the local snapshots of the last 7
days that are not there yet into a restic repository in a Google Cloud Storage
bucket (Coldline), at `gs:<bucket>:/pi5`. So a night that failed is filled in by
the next one. Then it prunes with the same policy as the local repository. That is the third copy, the one that
survives the house. It uses the same password file as the local repository.

| File | Installed to |
|---|---|
| `pi5-offsite.sh` | `/usr/local/sbin/pi5-offsite.sh` |
| `pi5-offsite.service`, `pi5-offsite.timer` | `/etc/systemd/system/`. Every night at 04:30, after `pi5-backup.service` |

- The bucket and project names are not in git. They are read from
  `/etc/pi5-backup/offsite.env`, and the Google key from
  `/root/.config/pi5-backup/gcs-key.json`. The script refuses to run without
  either. Setup is in [section 4 of the setup guide](../../../docs/pi5-setup.md#4-off-site-backup).
- It takes the same lock as `pi5-backup.sh`, waiting up to 4 hours, so a copy
  never overlaps a backup (and a long copy delays that night's backup: the
  nightly run fails with "another backup or check is still running" and tries
  again the next night).
- The key can delete, but only under `pi5/`. The bucket's soft delete keeps
  deleted objects for 7 days, in case the key is stolen.
- Coldline bills reads, so pruning uses `--repack-cacheable-only`: it removes
  packs that are wholly unused and never downloads file data. The script also
  never runs `check --read-data`.
- The first run uploads everything (about 140 GiB), limited to
  `OFFSITE_LIMIT_KIBS` (default 3000 KiB/s) so Wi-Fi stays usable: it takes
  hours. After that only new data goes up.
- A remote repository that does not exist is created with the local one's
  chunker parameters; an existing one is never re-initialised.
- On success it writes `/mnt/storage/backups/offsite-last-success`. restic's
  cache and temp files stay on the data disk (`cache-offsite`, `tmp`).

```bash
systemctl list-timers 'pi5-offsite*'
journalctl -u pi5-offsite.service -n 50 --no-pager
sudo cat /mnt/storage/backups/offsite-last-success
sudo systemctl start --no-block pi5-offsite.service    # run now
```
