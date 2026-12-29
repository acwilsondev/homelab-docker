#!/bin/bash
# Report how a backup job ended to its push monitor in Uptime Kuma. systemd runs
# this as each job's ExecStopPost, so it also covers timeouts and kills:
#
#   pi5-kuma-push.sh <unit>    reads SERVICE_RESULT, set by systemd
#
# A job that never runs sends nothing, and its monitor goes down by itself.
set -euo pipefail

UNIT=${1:?usage: pi5-kuma-push.sh <unit>}
ENV_FILE=${KUMA_ENV_FILE:-/etc/pi5-backup/kuma.env}
KUBECONFIG=${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
export KUBECONFIG

die() { echo "pi5-kuma-push: ERROR: $*" >&2; exit 1; }

[ -s "$ENV_FILE" ] || die "$ENV_FILE is missing or empty (see docs/pi5-setup.md, section 5)"
# shellcheck disable=SC1090
. "$ENV_FILE"
case $UNIT in
  pi5-backup.service) name=KUMA_TOKEN_BACKUP ;;
  pi5-backup-check.service) name=KUMA_TOKEN_CHECK ;;
  pi5-offsite.service) name=KUMA_TOKEN_OFFSITE ;;
  *) die "no monitor for $UNIT" ;;
esac
token=${!name:-}
[ -n "$token" ] || die "$name is not set in $ENV_FILE"

if [ "${SERVICE_RESULT:-}" = success ]; then
  status=up msg=OK
else
  status=down msg="failed: ${SERVICE_RESULT:-unknown}"
fi

# The public address is behind Authelia, so talk to the service directly.
if [ -z "${KUMA_URL:-}" ]; then
  ip=$(timeout 30 kubectl -n uptime-kuma get service uptime-kuma -o jsonpath='{.spec.clusterIP}') ||
    die "cannot look up the uptime-kuma service"
  KUMA_URL=http://$ip:3001
fi
# The URL holds the token: pass it on stdin, so it is not in the process list.
printf 'url = "%s/api/push/%s"\n' "$KUMA_URL" "$token" |
  curl -fsS -o /dev/null --max-time 20 --retry 5 --retry-delay 10 --retry-all-errors \
    --get --data-urlencode "status=$status" --data-urlencode "msg=$msg" --config - ||
  die "Uptime Kuma did not accept the report for $UNIT"
echo "pi5-kuma-push: $UNIT is $status"
