# 2026-12-30 — Add Pecking Order

## Why

A self-hosted app for ranking things (restaurants, movies and so on) by picking
favorites one pair at a time:
[acwilsondev/pecking-order](https://github.com/acwilsondev/pecking-order).

## Decision

- `ghcr.io/acwilsondev/pecking-order` on `app-template`, at
  `rank.anarchy.pizza`, pinned to a commit tag. Those tags have no order, so
  Renovate does not update it: a new build is a change to the tag in
  `values.yaml`. (Changed the next day:
  [Renovate updates it now](2026-12-31-auto-update-pecking-order.md).)
- Its own `postgres:18`, as [Vikunja](../../k8s/apps/vikunja/values.yaml) has.
- Native OIDC against Authelia, with `client_secret_basic` and PKCE. Password
  sign-in is off, so the app's first-visit `/setup` page does not exist and
  nobody can claim the admin account. Members of `admins` are app admins, and
  anyone else Authelia lets in gets an ordinary account.
- No forward-auth middleware, only the CrowdSec bouncer.
- `ADDRESS_HEADER` and `XFF_DEPTH` are unset: the app reads the client address
  only to limit password sign-ins.
- The liveness probe is a TCP check. `/healthz`, used for startup and
  readiness, also fails when Postgres is down, which a restart would not fix.
- The pi5 backup dumps the database with `pg_dump` and skips its data volume.

## By hand

The secrets and the Authelia client are not in git. Make them before the merge,
and point DNS at pi5 first: the name is on the shared certificate. Install the
updated `pi5-backup.sh` only after the new Postgres is running, because a
`pg_dump` of a missing deployment stops the whole backup. The commands are in
the pull request that added the app.
