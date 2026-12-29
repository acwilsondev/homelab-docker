# Kubernetes / Helm / Argo CD layout

The live deployment layout, one directory per app, for the k3s stack
described in `migration_plan.md` (the Docker Compose configs each app was
migrated from are no longer kept in the repo — see git history before
2026-08-20 if you need one). This directory is what Argo CD syncs —
nothing here is applied by hand once the root app is bootstrapped.

- `pi5/root-app.yaml` — the single Argo CD `Application` (app-of-apps
  root) that watches `k8s/apps/` and `k8s/pi5/manifests/` on `main` and
  auto-syncs everything under them. Applied once, by hand, to bootstrap
  Argo CD itself: `kubectl apply -f k8s/pi5/root-app.yaml`.
- `apps/<app>/` — one directory per migrated app, each either plain
  Kubernetes manifests or a Helm chart + values file, depending on what
  that app needs. One Argo CD `Application` per app, same as one
  `docker-compose.yml` per app on the Compose side.

Rollout order, blockers, and the reasoning behind the toolchain choices
live in `migration_plan.md`, not here — this file only documents the
directory layout.

- `pi5/` — what is specific to the host, a Raspberry Pi 5.
  `pi5/manifests/` holds the certificate, the header-auth routes and the
  Tailscale services. Navidrome is in `pi5/navidrome/`, with its
  `Application` in `pi5/manifests/`. `pi5/backup/` and `pi5/host/` are
  installed by hand. See `../docs/pi5-setup.md`.
