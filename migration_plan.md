# Kubernetes / Helm / Argo CD Migration: Index

The full decision-by-decision record of moving this stack from Docker
Compose (14 apps, one `docker-compose.yml` per app, manually applied via
`update-all-apps.sh`) onto a single-node k3s cluster with Helm-packaged
apps and Argo CD doing GitOps sync. Each entry below is its own
self-contained record — the why, what was decided, what broke, how it was
verified — under `docs/architecture_record/`, in the order things actually
happened. This file is just the index.

1. [2026-08-10 — Migrate from Compose to k3s + Helm + Argo CD](docs/architecture_record/2026-08-10-migrate-from-compose-to-k3s-helm-argocd.md) — why, toolchain choice, known blockers, planned rollout order.
2. [2026-08-13 — Stand up k3s alongside Compose](docs/architecture_record/2026-08-13-stand-up-k3s-alongside-compose.md) — rollout step 1, no cutover yet.
3. [2026-08-13 — Prove the pattern on low-risk apps](docs/architecture_record/2026-08-13-prove-the-pattern-on-low-risk-apps.md) — rollout step 2/3: Dozzle, Uptime Kuma, SearXNG.
4. [2026-08-13 — Migrate the SSO-critical path](docs/architecture_record/2026-08-13-migrate-the-sso-critical-path.md) — rollout step 4: LLDAP → Authelia, parallel and isolated.
5. [2026-08-13 — Migrate remaining apps](docs/architecture_record/2026-08-13-migrate-remaining-apps.md) — rollout step 5: Vaultwarden, FreshRSS, Calibre-web, Open WebUI, Vikunja, Homarr, Matrix/Synapse + Element-web.
6. [2026-08-13 — Migrate real data](docs/architecture_record/2026-08-13-migrate-real-data.md) — backup/restore for every app with real data, not a fresh cutover.
7. [2026-08-13 — Wire up OIDC](docs/architecture_record/2026-08-13-wire-up-oidc.md) — Authelia as OIDC provider, per-app client config.
8. [2026-08-13 — Cut over to Traefik + cert-manager](docs/architecture_record/2026-08-13-cutover-traefik-and-cert-manager.md) — the actual cutover, the IPv6 detour, post-cutover verification.
9. [2026-08-13 — Close out the known migration blockers](docs/architecture_record/2026-08-13-close-out-known-blockers.md) — final status of every blocker from entry 1.
10. [2026-08-20 — Bring CrowdSec's k3s deployment under GitOps management](docs/architecture_record/2026-08-20-bring-crowdsec-under-gitops.md) — a post-cutover gap found and fixed during a docs pass.
11. [2026-09-10 — Bring Authelia's server config under GitOps, and loosen session lifetimes](docs/architecture_record/2026-09-10-bring-authelia-config-under-gitops.md) — same drift class as #10: `configuration.yml` was hand-applied and never deployed by git.
12. [2026-12-13 — Prepare pi5 as the next host](docs/architecture_record/2026-12-13-prepare-pi5-cluster.md) — a second root app for a Raspberry Pi 5, without the local AI apps. Not yet installed.
13. [2026-12-13 — Stop Argo CD regenerating CrowdSec's LAPI secrets](docs/architecture_record/2026-12-13-keep-crowdsec-lapi-secrets.md) — corrects #10: `ignoreDifferences` alone did not protect them.
14. [2026-12-14 — Authenticate the CrowdSec agent with a client certificate](docs/architecture_record/2026-12-14-crowdsec-agent-client-certificate.md) — the agent comes back after a reboot.
15. [2026-12-14 — Load the CrowdSec bouncer plugin from disk](docs/architecture_record/2026-12-14-vendor-traefik-bouncer-plugin.md) — a late network at boot no longer disables every route.
16. [2026-12-16 — Let Argo CD on pi5 manage the certificate](docs/architecture_record/2026-12-16-sync-pi5-certificate.md) — replaces the hand apply from #12.
17. [2026-12-16 — Let only Traefik reach Calibre-Web](docs/architecture_record/2026-12-16-restrict-calibre-web-ingress.md) — no other pod can send it a forged `Remote-User`.
18. [2026-12-16 — Let only Traefik reach FreshRSS](docs/architecture_record/2026-12-16-restrict-freshrss-ingress.md) — the same fix for the other header-auth app on pi5.
19. [2026-12-16 — Add Navidrome on pi5](docs/architecture_record/2026-12-16-add-navidrome.md) — the music library, in a browser and in phone apps, with one route that skips Authelia.
20. [2026-12-28 — Add Pinry](docs/architecture_record/2026-12-28-add-pinry.md) — an image board behind Authelia.
21. [2026-12-28 — Remove SearXNG](docs/architecture_record/2026-12-28-remove-searxng.md) — Open WebUI loses web search; the namespace is deleted by hand.
22. [2026-12-29 — Remove Homarr](docs/architecture_record/2026-12-29-remove-homarr.md) — the dashboard was not worth its memory; the namespace is deleted by hand.
23. [2026-12-29 — Retire anarchy-pizza](docs/architecture_record/2026-12-29-retire-anarchy-pizza.md) — pi5 is the only cluster; Open WebUI and vikunja-tagger are gone.
24. [2026-12-29 — Nightly off-site backups that prune themselves](docs/architecture_record/2026-12-29-nightly-offsite-with-pruning.md) — same retention as the local backup, and failures reach Uptime Kuma.
25. [2026-12-30 — Remove Pinry](docs/architecture_record/2026-12-30-remove-pinry.md) — the image board is not kept; the namespace is deleted by hand.
26. [2026-12-30 — Add Pecking Order](docs/architecture_record/2026-12-30-add-pecking-order.md) — ranking by pairwise picks, signed in through Authelia.
27. [2026-12-31 — Add Otter Wiki](docs/architecture_record/2026-12-31-add-otterwiki.md) — a wiki stored in git, behind Authelia with no second login.
28. [2026-12-31 — Remove Otter Wiki](docs/architecture_record/2026-12-31-remove-otterwiki.md) — not wanted after all; the namespace is deleted by hand.
29. [2026-12-31 — Add a landing page at anarchy.pizza](docs/architecture_record/2026-12-31-add-landing-page.md) — one static list of the apps, behind Authelia.
30. [2026-12-31 — Fix the landing page's 403](docs/architecture_record/2026-12-31-fix-landing-page-403.md) — the server refuses the symlinks of a ConfigMap directory mount.

Real production incidents (outages, root cause, fix, follow-up) are
tracked separately under `docs/incidents/`, not here — several of the
entries above reference specific ones where an incident directly shaped a
decision.

Old Traefik/Authelia SSO rollout history (the original NPM→Traefik
cutover on Compose) lives in git history as `archived/migration_plan.md`,
removed from the working tree in the 2026-08-20 repo cleanup along with
the rest of the Docker Compose configs it documents.
