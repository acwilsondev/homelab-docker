#!/bin/bash
# Nightly restic backup of pi5's data disk. Run as root by pi5-backup.service.
#
#   pi5-backup.sh          back up, then apply the retention policy
#   pi5-backup.sh check    verify a 5% sample of the stored data (weekly)
#
# Everything that changes while apps run is first copied into a staging folder
# with a tool that is safe on live data (pg_dump, SQLite's online .backup), and
# the live files are left out of the file backup. See README.md.
set -euo pipefail
umask 077

STORAGE=${STORAGE:-/mnt/storage}
BACKUP_ROOT=${BACKUP_ROOT:-$STORAGE/backups}
PASSWORD_FILE=${PASSWORD_FILE:-/root/.restic-password}
LOCK_FILE=${LOCK_FILE:-/run/pi5-backup.lock}
KUBECONFIG=${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
export KUBECONFIG

REPO=$BACKUP_ROOT/restic
STAGING=$BACKUP_ROOT/staging
WORK=$BACKUP_ROOT/work
VOLUMES=$STORAGE/cluster/volumes
APP_FILES=$STORAGE/cluster/storage
SHARE=$STORAGE/share

# restic's cache and temp files default to /root/.cache and /tmp, which are on
# the SD card. Keep them on the data disk.
export RESTIC_REPOSITORY=$REPO
export RESTIC_PASSWORD_FILE=$PASSWORD_FILE
export RESTIC_CACHE_DIR=$BACKUP_ROOT/cache
export TMPDIR=$BACKUP_ROOT/tmp

# Volumes left out of the file backup. Names are <namespace>_<claim>.
# The Postgres data dirs are covered by the dumps below.
SKIP_VOLUMES=(
  matrix_matrix-postgresql-data
  vikunja_vikunja-postgres-data
  pecking-order_pecking-order-postgres-data
)
# <namespace>/<deployment> of each Postgres, dumped with pg_dump.
POSTGRES=(
  vikunja/vikunja-postgresql
  matrix/matrix-postgresql
  pecking-order/pecking-order-postgresql
)

STEP=starting
log() { echo "pi5-backup: $*"; }
die() { echo "pi5-backup: ERROR: $*" >&2; exit 1; }
on_exit() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "pi5-backup: FAILED (exit $rc) during: $STEP" >&2
  fi
}
trap on_exit EXIT

[ "$(id -u)" = 0 ] || die "run as root"
case ${1:-backup} in
  backup | check) MODE=${1:-backup} ;;
  *) die "usage: $0 [backup|check]" ;;
esac

STEP="checking the disk and password file"
mountpoint -q "$STORAGE" || die "$STORAGE is not mounted; refusing to write backups to the SD card"
[ -s "$PASSWORD_FILE" ] || die "$PASSWORD_FILE is missing or empty (see k8s/pi5/backup/README.md)"
install -d -m 700 "$BACKUP_ROOT" "$RESTIC_CACHE_DIR" "$TMPDIR"

STEP="taking the lock"
exec 9>"$LOCK_FILE"
if [ "$MODE" = check ]; then
  # Wait out a long backup instead of failing.
  flock -w 43200 9 || die "gave up waiting for a running backup"
else
  flock -n 9 || die "another backup or check is still running"
fi

if [ "$MODE" = check ]; then
  STEP="restic check"
  restic check --read-data-subset=5%
  log "check ok"
  exit 0
fi

# ---------------------------------------------------------------- staging
STEP="rebuilding the staging folder"
rm -rf "$STAGING" "$WORK"
install -d -m 700 "$STAGING"/{sqlite,postgres,kubernetes} "$WORK"
EXCLUDES=$WORK/excludes
: >"$EXCLUDES"

# restic exclude patterns treat * ? [ and \ specially.
exclude() {
  local p=$1
  p=${p//\\/\\\\}
  p=${p//\*/\\*}
  p=${p//\?/\\?}
  p=${p//\[/\\[}
  printf '%s\n' "$p" >>"$EXCLUDES"
}

is_skipped() {
  local s
  for s in "${SKIP_VOLUMES[@]}"; do [ "$1" = "$s" ] && return 0; done
  return 1
}

# A copy must pass PRAGMA integrity_check. The exception is a database with a
# virtual table the stock sqlite3 CLI cannot load (Calibre's FTS tables use a
# "calibre" tokenizer): integrity_check then errors out, so only check that the
# copy is a whole, readable SQLite file. Any other failure is fatal.
verify_sqlite_copy() {
  local src=$1 dest=$2 out pages psize src_size dest_size
  out=$(sqlite3 "$dest" 'PRAGMA integrity_check;' 2>&1) || true
  [ "$out" = ok ] && return 0
  case $out in
    *"no such tokenizer"* | *"no such module"*)
      echo "pi5-backup: WARNING: cannot run integrity_check on $src ($out); checking the copy's page count and size instead" >&2
      pages=$(sqlite3 "$dest" 'PRAGMA page_count;' 2>&1) || die "copy of $src is unreadable: $pages"
      psize=$(sqlite3 "$dest" 'PRAGMA page_size;' 2>&1) || die "copy of $src is unreadable: $psize"
      sqlite3 "$dest" 'PRAGMA schema_version;' >/dev/null 2>&1 || die "copy of $src has no readable schema"
      case $pages$psize in *[!0-9]*) die "copy of $src is not a SQLite file: $pages / $psize" ;; esac
      src_size=$(stat -c %s "$src")
      dest_size=$(stat -c %s "$dest")
      [ "$pages" -gt 0 ] && [ "$dest_size" -eq $((pages * psize)) ] ||
        die "copy of $src is truncated or damaged ($dest_size bytes, $pages pages of $psize)"
      # The copy includes the WAL, so it can be larger than the main file but
      # not much smaller.
      [ "$dest_size" -ge "$src_size" ] ||
        die "copy of $src ($dest_size bytes) is smaller than the original ($src_size bytes)"
      ;;
    *) die "backup of $src failed its integrity check: $out" ;;
  esac
}

# Copy every SQLite file under $1 into staging/sqlite/$2/ and leave the live
# file (and its -wal/-shm/-journal) out of the file backup.
backup_sqlite_under() {
  local root=$1 key=$2 list=$WORK/sqlite.list f rel dest suffix
  find "$root" -type f -size +99c -print0 >"$list"
  while IFS= read -r -d '' f; do
    # Real SQLite files start with "SQLite format 3" and a NUL byte.
    [ "$(head -c 15 -- "$f" | tr -d '\0')" = "SQLite format 3" ] || continue
    case $f in
      *[\'\"$'\n']*) die "SQLite file name has a quote or newline: $f" ;;
    esac
    rel=${f#"$root"/}
    dest=$STAGING/sqlite/$key/$rel
    install -d -m 700 "$(dirname "$dest")"
    sqlite3 -bail -cmd '.timeout 60000' "$f" ".backup '$dest'" ||
      die "sqlite3 .backup failed for $f"
    verify_sqlite_copy "$f" "$dest"
    chown --reference="$f" "$dest"
    chmod --reference="$f" "$dest"
    for suffix in '' -wal -shm -journal; do exclude "$f$suffix"; done
    log "sqlite: $key/$rel"
  done <"$list"
}

STEP="copying SQLite databases"
[ -d "$VOLUMES" ] || die "$VOLUMES does not exist"
volume_count=0
for vol in "$VOLUMES"/pvc-*_*_*; do
  [ -d "$vol" ] || continue
  base=${vol##*/}
  key=${base#pvc-*_} # <namespace>_<claim>; neither can contain "_"
  if is_skipped "$key"; then
    exclude "$vol"
    continue
  fi
  volume_count=$((volume_count + 1))
  backup_sqlite_under "$vol" "$key"
done
[ "$volume_count" -gt 0 ] || die "found no cluster volumes in $VOLUMES"
# Calibre's metadata.db and other library databases live with the books.
if [ -d "$APP_FILES" ]; then backup_sqlite_under "$APP_FILES" app-files; fi

STEP="dumping Postgres"
for db in "${POSTGRES[@]}"; do
  ns=${db%/*}
  dep=${db#*/}
  out=$STAGING/postgres/$ns-$dep.dump
  # shellcheck disable=SC2016 # $POSTGRES_* must expand inside the pod, not here
  timeout 1800 kubectl -n "$ns" exec "deploy/$dep" -- \
    sh -c 'pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB"' >"$out" ||
    die "pg_dump failed for $db"
  [ "$(head -c 5 -- "$out")" = PGDMP ] || die "dump of $db is empty or not a pg_dump archive"
  log "postgres: $ns-$dep.dump ($(stat -c %s "$out") bytes)"
done

STEP="dumping Kubernetes secrets"
secrets=$STAGING/kubernetes/secrets.json
timeout 300 kubectl get secrets -A -o json >"$secrets" || die "kubectl get secrets failed"
[ "$(head -c 1 -- "$secrets")" = "{" ] || die "secrets dump is empty or not JSON"
log "kubernetes: secrets.json"

# ---------------------------------------------------------------- restic
STEP="opening the restic repository"
if [ ! -e "$REPO/config" ]; then
  log "creating the repository at $REPO"
  restic init
fi
restic cat config >/dev/null || die "cannot open the repository at $REPO (wrong password file?)"

STEP="restic backup"
restic backup --host pi5 --tag nightly --exclude-caches --exclude-file "$EXCLUDES" \
  "$VOLUMES" "$APP_FILES" "$SHARE" "$STAGING"

STEP="restic forget"
restic forget --host pi5 --group-by host \
  --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune

STEP="recording success"
date -u +%Y-%m-%dT%H:%M:%SZ >"$BACKUP_ROOT/last-success"
log "done"
