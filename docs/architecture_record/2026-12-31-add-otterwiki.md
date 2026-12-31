# 2026-12-31 — Add Otter Wiki

## Why

A wiki for the household, with pages kept as Markdown in a git repository:
[Otter Wiki](https://github.com/redimp/otterwiki).

## Decision

- `redimp/otterwiki:2.29.0` on `app-template`, at `wiki.anarchy.pizza`, with
  one 1Gi claim at `/app-data` (git repository, SQLite database and
  `settings.cfg`).
- Header-auth SSO (`AUTH_METHOD=PROXY_HEADER`), so there is no second login.
  `admins` and `users` can read, edit and upload; only `admins` can change
  settings. See [single sign-on](../architecture/single-sign-on.md).
- The app has no trusted-proxy list, so a NetworkPolicy lets only the Traefik
  pods connect.
- No hand-made secret. The image writes a random `SECRET_KEY` into
  `settings.cfg` on first start, and the app refuses to start with its built-in
  default.
- The image starts as root, gives `/app-data` to `www-data` (uid 33) and runs
  the app as that user.
- Startup and readiness use `/-/healthz`, which needs no headers. Liveness is a
  TCP check, so a git or database error does not cause restart loops.
- The pi5 backup needs no change: it finds the volume and its SQLite database
  by itself.

## Checked before the change

The 2.29.0 code was run from source (not the image), with the environment
`helm template` renders, and each route in its URL map was requested without a
valid identity.

- Without `Remote-Name`, `Remote-Email` or an allowed group, no page,
  attachment, feed, sitemap, search or git-over-HTTP request returned wiki
  content, and no write changed anything. The app's own static pages (about,
  help, syntax, the empty create form) are served to anyone who reaches it.
- `users` could read, edit and upload, and got 403 on admin settings. `admins`
  alone could do everything.
- A client's `Remote_Groups` header (underscore) was ignored.

## Limits

- The image itself was not run before the merge.
- Git clone and push over HTTP are off by default. If an admin turns them on,
  they cannot work with a git client, which cannot sign in to Authelia.
- Pages that a signed-out or unknown visitor should never reach (password
  reset, registration) return HTTP 500 in this mode. They expose nothing.
