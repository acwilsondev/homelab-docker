# Restoring from the pi5 backup

How to get data back from the nightly restic backup described in
[`k8s/pi5/backup/README.md`](../k8s/pi5/backup/README.md). Everything runs on
pi5 as root. The backup is on the same disk as the data, so it covers deleted
files, bad upgrades and corrupted data, not a lost disk.

You need the repository password (`/root/.restic-password`, and the copy in
your password manager).

## 0. Set up the shell

```bash
sudo -i
export RESTIC_REPOSITORY=/mnt/storage/backups/restic
export RESTIC_PASSWORD_FILE=/root/.restic-password
export RESTIC_CACHE_DIR=/mnt/storage/backups/cache
export TMPDIR=/mnt/storage/backups/tmp
restic snapshots
```

Restore into a scratch folder, **not** over live data, and not inside
`/mnt/storage/share` (Samba shows that folder on S:). restic restores the full
original path below the target, so a file backed up from
`/mnt/storage/share/a.txt` lands in `/mnt/storage/restore/mnt/storage/share/a.txt`.

```bash
mkdir -p /mnt/storage/restore
restic ls latest /mnt/storage/backups/staging     # databases and secrets
restic ls --long latest /mnt/storage/share        # browse a folder
```

`latest` is the newest snapshot. Use an ID from `restic snapshots` to go back
to an older day. Delete `/mnt/storage/restore` when you are done.

## 1. A file from the share or the books

```bash
restic restore latest --target /mnt/storage/restore \
  --include /mnt/storage/share/some/folder/file.txt
ls -l /mnt/storage/restore/mnt/storage/share/some/folder/
```

Copy it back where you want it, with `cp -p`.

## 2. An app's volume (files and SQLite)

A volume is two parts: its files (restic's copy of the volume directory, with
the live databases left out) and its databases (copied by SQLite's online
backup into `staging/sqlite/<namespace>_<claim>/`). Restore both. Volume
directory names change when a cluster is rebuilt (`pvc-<uuid>_<namespace>_<claim>`),
so everything below is matched by `<namespace>_<claim>`, the **key**.

Helper used below, to find a volume's current directory:

```bash
vol() {
  local d=(/mnt/storage/cluster/volumes/pvc-*_"$1")
  [ ${#d[@]} -eq 1 ] && [ -d "${d[0]}" ] || { echo "no single volume for $1" >&2; return 1; }
  echo "${d[0]}"
}
```

Restore into the scratch folder (example: Vaultwarden):

```bash
key=vaultwarden_vaultwarden-data-vaultwarden-0
restic restore latest --target /mnt/storage/restore \
  --include "/mnt/storage/cluster/volumes/pvc-*_$key" \
  --include "/mnt/storage/backups/staging/sqlite/$key"
files=$(echo /mnt/storage/restore/mnt/storage/cluster/volumes/pvc-*_"$key")
dbs=/mnt/storage/restore/mnt/storage/backups/staging/sqlite/$key
ls -l "$files" "$dbs"
```

Check the database copy before using it:

```bash
sqlite3 "$dbs/db.sqlite3" 'PRAGMA integrity_check;'   # ok
```

If only one database file is damaged, stop the app (below), delete that file's
`-wal` and `-shm` files in the live volume, copy the restored file over it
with `cp -p`, and start the app. To restore the whole volume, do the same with
rsync:

```bash
# stop the app first (next block), then:
dst=$(vol "$key")
rsync -a --delete "$files"/ "$dst"/
rsync -a "$dbs"/ "$dst"/
```

The first rsync leaves out the databases (the backup never held the live
ones), and `--delete` removes whatever is in the volume now, including a
damaged database and its `-wal` and `-shm`. The second puts the databases back.
Owners and modes come back as they were.

**Stopping and starting one app.** Argo CD puts replicas back, so turn auto-sync
off on the root app and the app first, as in
[section 2 of the setup guide](pi5-setup.md#2-stop-the-apps), then scale down:

```bash
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
off='{"spec":{"syncPolicy":{"automated":null}}}'
kubectl -n argocd patch application homelab-docker --type merge -p "$off"
kubectl -n argocd patch application vaultwarden --type merge -p "$off"
kubectl -n vaultwarden scale statefulset vaultwarden --replicas=0   # deployments: scale deploy <name>
kubectl -n vaultwarden get pods                                      # wait until it is gone
```

After the restore, turn auto-sync back on and let Argo CD start it. Apply the
root app from a checkout of `main`; it resets each child's sync policy and
replicas:

```bash
kubectl apply -f k8s/pi5/root-app.yaml
kubectl -n argocd get applications     # all Synced and Healthy
```

## 3. Postgres (Vikunja, Matrix, Pecking Order)

The dumps are in `staging/postgres/<namespace>-<deployment>.dump`
(`vikunja-vikunja-postgresql.dump`, `matrix-matrix-postgresql.dump`,
`pecking-order-pecking-order-postgresql.dump`).
Stop the apps that use the database, but leave the Postgres pod running, as in
the example above. Then restore the dump. This deletes what is in the database
now:

```bash
restic restore latest --target /mnt/storage/restore \
  --include /mnt/storage/backups/staging/postgres
dump=/mnt/storage/restore/mnt/storage/backups/staging/postgres/vikunja-vikunja-postgresql.dump
ns=vikunja; d=deploy/vikunja-postgresql; opts=''
# Matrix needs: ns=matrix; d=deploy/matrix-postgresql; opts='-T template0 -E UTF8 --lc-collate=C --lc-ctype=C'
# Pecking Order: ns=pecking-order; d=deploy/pecking-order-postgresql; opts=''
#   and dump=.../staging/postgres/pecking-order-pecking-order-postgresql.dump
kubectl -n "$ns" exec "$d" -- sh -c "dropdb -U \"\$POSTGRES_USER\" --force \"\$POSTGRES_DB\" && createdb -U \"\$POSTGRES_USER\" $opts \"\$POSTGRES_DB\""
kubectl -n "$ns" exec -i "$d" -- \
  sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --exit-on-error' < "$dump"
```

Then start the apps again as above.

## 4. Kubernetes secrets

`staging/kubernetes/secrets.json` holds every secret in the cluster. Read one
value (needs `jq`; `apt install jq`):

```bash
restic restore latest --target /mnt/storage/restore \
  --include /mnt/storage/backups/staging/kubernetes
s=/mnt/storage/restore/mnt/storage/backups/staging/kubernetes/secrets.json
jq -r '.items[] | select(.metadata.namespace=="authelia" and .metadata.name=="authelia-secrets") | .data | keys[]' "$s"
jq -r '.items[] | select(.metadata.namespace=="authelia" and .metadata.name=="authelia-secrets") | .data.SOME_KEY' "$s" | base64 -d
```

Put one secret back (strips the fields the API server refuses):

```bash
jq '.items[] | select(.metadata.namespace=="authelia" and .metadata.name=="authelia-secrets")
    | del(.metadata.uid, .metadata.resourceVersion, .metadata.creationTimestamp, .metadata.managedFields, .metadata.ownerReferences)' "$s" |
  kubectl apply -f -
```

Delete the restored file afterwards (`rm -r /mnt/storage/restore`): it is the
whole cluster's secrets in the clear.

## 5. Rebuilding the cluster

After reinstalling pi5 ([setup guide, section 1](pi5-setup.md#1-bootstrap-pi5)),
with `/mnt/storage` still intact and the apps synced once so that every volume
exists and then stopped ([section 2](pi5-setup.md#2-stop-the-apps)):

```bash
apt-get install -y restic sqlite3 rsync
# put the password from your password manager in /root/.restic-password (mode 0600)
restic restore latest --target /mnt/storage/restore \
  --include '/mnt/storage/cluster/volumes' --include '/mnt/storage/backups/staging'
restore=/mnt/storage/restore/mnt/storage
for old in "$restore"/cluster/volumes/pvc-*; do
  key=${old##*/}; key=${key#pvc-*_}
  dst=$(vol "$key") || { echo "skipping $key"; continue; }
  rsync -a --delete "$old"/ "$dst"/
  [ -d "$restore/backups/staging/sqlite/$key" ] && rsync -a "$restore/backups/staging/sqlite/$key"/ "$dst"/
done
```

`vol` is the helper from section 2. Volumes the new cluster does not have are
skipped, and the raw Postgres data dirs, which were never backed up, are not
in the backup.
Restore the Postgres databases from their dumps (section 3), and the books
from `/mnt/storage/cluster/storage` with `restic restore --include`, then
`rsync` as above. The Calibre library's `metadata.db` is under
`staging/sqlite/app-files/media/books/`. Last, apply the root app (section 2) and check
every login.

## 6. Check that the backups are good

The weekly `pi5-backup-check` reads a 5% sample. Do a real restore now and
then (section 2 into the scratch folder is enough, then compare), and look at
the last run:

```bash
cat /mnt/storage/backups/last-success
journalctl -u pi5-backup.service -n 30 --no-pager
```

If the password is lost the repository cannot be opened and the data in it is
gone. There is no recovery.
