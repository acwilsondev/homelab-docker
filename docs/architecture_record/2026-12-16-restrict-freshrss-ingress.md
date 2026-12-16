# 2026-12-16 — Let only Traefik reach FreshRSS

## Why

FreshRSS trusts `Remote-User` from any address in `TRUSTED_PROXY`, which is
the whole pod network. Any pod could sign in as any user, and with
`http_auth_auto_register` on, create new ones. This is the gap noted in
[the Calibre-Web decision](2026-12-16-restrict-calibre-web-ingress.md).

## Decision

The same fix: a NetworkPolicy (`k8s/apps/freshrss/networkpolicy.yaml`)
allows ingress to port 80 only from the Traefik pods.

## Checked before the change (read-only, on pi5)

- Uptime Kuma and Homarr refer to FreshRSS by its public URL. No ConfigMap,
  Deployment or CronJob refers to the in-cluster service.
- Feed refresh is a cron job inside the FreshRSS container that runs PHP
  directly, not over HTTP.
- Mobile and API clients use the public URL, so they arrive through Traefik.
  Authelia already redirects `/api/` requests that have no session, and this
  change does not alter that.
- The running pod's label and port match the policy, and the API server
  accepted the manifest in a server-side dry run.
