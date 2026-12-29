#!/bin/bash
# Nightly off-site copy of pi5's restic snapshots to a Google Cloud Storage
# bucket, with the same retention as the local repository. Run as root by pi5-offsite.service. See README.md.
#
# Coldline bills reads, so pruning only drops packs that are wholly unused and
# never downloads file data to repack it. Do not add "check --read-data" here.
set -euo pipefail
umask 077

STORAGE=${STORAGE:-/mnt/storage}
BACKUP_ROOT=${BACKUP_ROOT:-$STORAGE/backups}
PASSWORD_FILE=${PASSWORD_FILE:-/root/.restic-password}
LOCK_FILE=${LOCK_FILE:-/run/pi5-backup.lock}
LOCK_WAIT=${LOCK_WAIT:-14400} # seconds to wait for a running backup or check
ENV_FILE=${OFFSITE_ENV_FILE:-/etc/pi5-backup/offsite.env}
KEY_FILE=${OFFSITE_KEY_FILE:-/root/.config/pi5-backup/gcs-key.json}

REPO=$BACKUP_ROOT/restic

STEP=starting
log() { echo "pi5-offsite: $*"; }
die() { echo "pi5-offsite: ERROR: $*" >&2; exit 1; }
on_exit() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "pi5-offsite: FAILED (exit $rc) during: $STEP" >&2
  fi
}
trap on_exit EXIT

[ "$(id -u)" = 0 ] || [ -n "${OFFSITE_TEST:-}" ] || die "run as root"

STEP="reading the settings"
[ -s "$ENV_FILE" ] || die "$ENV_FILE is missing or empty (see docs/pi5-setup.md, section 4)"
[ -s "$KEY_FILE" ] || die "$KEY_FILE is missing or empty (see docs/pi5-setup.md, section 4)"
# The env file is root-owned and in /etc: it holds only OFFSITE_* names.
unset OFFSITE_BUCKET OFFSITE_PROJECT OFFSITE_PREFIX OFFSITE_LIMIT_KIBS
# shellcheck disable=SC1090
. "$ENV_FILE"
[ -n "${OFFSITE_BUCKET:-}" ] || die "OFFSITE_BUCKET is not set in $ENV_FILE"
[ -n "${OFFSITE_PROJECT:-}" ] || die "OFFSITE_PROJECT is not set in $ENV_FILE"
OFFSITE_PREFIX=${OFFSITE_PREFIX:-pi5}
OFFSITE_LIMIT_KIBS=${OFFSITE_LIMIT_KIBS:-3000}
case $OFFSITE_BUCKET in *[!a-z0-9._-]* | "") die "OFFSITE_BUCKET in $ENV_FILE is not a valid bucket name" ;; esac
case $OFFSITE_PREFIX in *[!A-Za-z0-9._-]* | "") die "OFFSITE_PREFIX in $ENV_FILE must be a single folder name" ;; esac
case $OFFSITE_LIMIT_KIBS in *[!0-9]* | "") die "OFFSITE_LIMIT_KIBS in $ENV_FILE must be a number (KiB/s)" ;; esac

REMOTE=gs:$OFFSITE_BUCKET:/$OFFSITE_PREFIX
# OFFSITE_REMOTE_OVERRIDE exists only so the logic can be tested against a
# local directory; never set it on pi5.
REMOTE=${OFFSITE_REMOTE_OVERRIDE:-$REMOTE}

STEP="checking the disk and password file"
mountpoint -q "$STORAGE" || [ -n "${OFFSITE_TEST:-}" ] || die "$STORAGE is not mounted"
[ -s "$PASSWORD_FILE" ] || die "$PASSWORD_FILE is missing or empty"
[ -e "$REPO/config" ] || die "no local restic repository at $REPO (has pi5-backup.sh run?)"

# restic's cache and temp files default to /root/.cache and /tmp, on the SD
# card. Keep them on the data disk. The local repository is only ever the
# source, passed as --from-repo; the remote is the repository restic works on.
unset RESTIC_REPOSITORY RESTIC_PASSWORD RESTIC_REPOSITORY_FILE RESTIC_FROM_REPOSITORY
export RESTIC_PASSWORD_FILE=$PASSWORD_FILE
export RESTIC_CACHE_DIR=$BACKUP_ROOT/cache-offsite
export TMPDIR=$BACKUP_ROOT/tmp
export RESTIC_REPOSITORY=$REMOTE
export GOOGLE_APPLICATION_CREDENTIALS=$KEY_FILE
export GOOGLE_PROJECT_ID=$OFFSITE_PROJECT
install -d -m 700 "$BACKUP_ROOT" "$RESTIC_CACHE_DIR" "$TMPDIR"

SRC=(--from-repo "$REPO" --from-password-file "$PASSWORD_FILE")
HINT="if restic says 'error while unlocking' or 403, may the key delete under $OFFSITE_PREFIX/ in the bucket?"

STEP="taking the lock"
exec 9>"$LOCK_FILE"
flock -w "$LOCK_WAIT" 9 || die "gave up waiting for a running backup or check"

STEP="opening the remote repository"
rc=0
restic cat config >/dev/null || rc=$?
case $rc in
  0) ;;
  10)
    # Exit 10: the repository does not exist. Only then is it created, with
    # the local repository's chunker parameters so that data deduplicates.
    STEP="creating the remote repository"
    log "no repository at $REMOTE yet: creating it"
    restic init "${SRC[@]}" --copy-chunker-params || die "restic init failed; $HINT"
    ;;
  *) die "cannot open the remote repository (restic exit $rc): check the network, $KEY_FILE and the bucket roles; $HINT" ;;
esac

# The last 7 days, not just the newest, so a night that failed is filled in by
# the next run. Snapshots already in the bucket are skipped. Older ones are left
# out: the bucket may have dropped them, and would get them back every night.
STEP="listing the local snapshots"
since=$(date -u -d '7 days ago' +%s)
list=$(restic -r "$REPO" snapshots --host pi5 --json | jq -r '.[] | "\(.id) \(.time)"')
SNAPSHOTS=()
while read -r id time; do
  [ -n "$id" ] || continue
  taken=$(date -d "$time" +%s) || die "cannot read the time of snapshot $id: $time"
  if [ "$taken" -ge "$since" ]; then SNAPSHOTS+=("$id"); fi
done <<<"$list"
[ "${#SNAPSHOTS[@]}" -gt 0 ] || die "no local snapshot from the last 7 days (is pi5-backup.service failing?)"

STEP="restic copy"
log "copying ${#SNAPSHOTS[@]} snapshots (upload limited to $OFFSITE_LIMIT_KIBS KiB/s)"
restic copy "${SRC[@]}" --limit-upload "$OFFSITE_LIMIT_KIBS" "${SNAPSHOTS[@]}" ||
  die "restic copy failed; $HINT"

STEP="confirming the snapshot arrived"
restic snapshots --host pi5 --latest 1 || die "cannot list the remote snapshots; $HINT"

# Same policy as pi5-backup.sh. An interrupted run leaves a lock behind; unlock
# removes only stale ones.
STEP="restic forget"
restic unlock
restic forget --host pi5 --group-by host \
  --keep-daily 7 --keep-weekly 4 --keep-monthly 6 \
  --prune --repack-cacheable-only --limit-upload "$OFFSITE_LIMIT_KIBS" ||
  die "restic forget failed; $HINT"

STEP="recording success"
date -u +%Y-%m-%dT%H:%M:%SZ >"$BACKUP_ROOT/offsite-last-success"
log "done"
