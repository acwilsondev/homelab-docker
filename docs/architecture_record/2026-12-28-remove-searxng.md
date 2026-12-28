# 2026-12-28 — Remove SearXNG

## Why

The owner asked for SearXNG to be removed. None of its data needs to be kept.

## Decision

- `k8s/apps/searxng/` and the `search.anarchy.pizza` route are deleted, and the
  name is dropped from both certificates, so that renewal does not depend on
  its DNS record.
- Open WebUI's web search used SearXNG. It is turned off, with no replacement
  provider.
- The pi5 backup no longer lists the SearXNG volumes.

## By hand after the merge

The root app prunes the `searxng` child `Application` and the IngressRoute.
The `Application` has no `resources-finalizer.argocd.argoproj.io` finalizer, so
Argo CD deletes only the `Application` object: the Deployments, Services, PVCs
and `searxng-secret` stay. On each cluster that synced the app:

```bash
kubectl delete namespace searxng
```

This deletes the volumes and their data.

Open WebUI stores the web search switch in its database, and the stored value
wins over `ENABLE_WEB_SEARCH`. Check that web search is off in the admin panel.

Older pi5 backups may still hold `searxng-config` until retention drops them.
