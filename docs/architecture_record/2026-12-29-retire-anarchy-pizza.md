# 2026-12-29 — Retire anarchy-pizza

## Why

`anarchy-pizza`, the x86 host this stack moved from, is offline and is not
expected back. `pi5` is the only cluster. The repo still described both, and the
README said to bootstrap with the old host's root app. That app has the same
name as pi5's, so applying it on pi5 would have replaced the live one.

## Decision

- Deleted, because only anarchy-pizza used them: `k8s/argocd/root-app.yaml`, and
  the certificate, header-auth routes and Tailscale services in `k8s/apps/` that
  `k8s/pi5/manifests/` replaces.
- Open WebUI (with Ollama) and `vikunja-tagger` are deleted, not parked. The
  owner does not plan to run them again.
- `k8s/pi5/rehearsal/` is deleted. It was for the time before the cutover.
- `k8s/pi5/root-app.yaml` no longer needs its excludes, and is now the only root
  app. The `k8s/pi5/` folder keeps its name, so that no live path moves.
- `docs/pi5-migration-runbook.md` is now `docs/pi5-setup.md`: how to rebuild pi5
  from its backups. The steps for the move and the rollback are gone.
  [The pi5 decision record](2026-12-13-prepare-pi5-cluster.md) still names the
  old file, which is in git history.

Nothing that runs on pi5 changes.

## By hand after the merge

Apply the root app once, to drop the excludes from the live copy. They match
nothing now, so this is only tidying:

```bash
kubectl apply -f k8s/pi5/root-app.yaml
```

## Left alone

- Vikunja still has `VIKUNJA_OUTGOINGREQUESTS_ALLOWNONROUTABLEIPS`, which was set
  for the tagger. Removing it restarts Vikunja, so it is a separate change.
- The off-site bucket's `anarchy-pizza/` folder. It is the old host's backup.
