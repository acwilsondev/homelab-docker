# Prepare pi5 as the next host

Decided 2026-12-13. The files are written; nothing has been installed on pi5
yet. The procedure is in `docs/pi5-migration-runbook.md`.

## Why

The stack is to move from `anarchy-pizza` (x86) to `pi5` (Raspberry Pi 5,
arm64, 16 GB). All images pi5 needs publish an arm64 build. anarchy-pizza
follows `main` with prune and self-heal, so pi5's files cannot change anything
under `k8s/apps/`.

## Decisions

- **No local AI on pi5.** Open WebUI and `vikunja-tagger` do not run there, so
  Vikunja tasks are no longer labelled automatically.
- **One set of app definitions.** `k8s/pi5/root-app.yaml` points at `k8s/apps/`
  with a directory exclude, plus `k8s/pi5/manifests/` for replacements. A
  separate copy of the apps would drift and need its own Renovate rules.
- **Two ingress files are copied.** Argo CD cannot exclude part of a file, so
  the header-auth routes and the certificate are repeated without `webui` and
  `llm.anarchy.pizza`.
- **The certificate is not synced.** DNS points at anarchy-pizza until cutover,
  so HTTP-01 on pi5 would fail repeatedly. pi5 rehearses with a copy of the
  current TLS secret.
- **A DNS override during rehearsal**, so pi5's pods reach pi5 and not
  anarchy-pizza for `*.anarchy.pizza`.
- **Cluster data on the USB disk**, with k3s refusing to start without it.

## Verification

Checked without touching either host's configuration: the exclude pattern with
the glob library Argo CD v3.5.1 uses, the DNS override in CoreDNS 1.14.6, the
charts rendered at their pinned versions, and arm64 manifests for the images.
Not checked: anything that needs a running pi5 cluster.
