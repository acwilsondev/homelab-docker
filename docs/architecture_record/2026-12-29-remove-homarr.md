# 2026-12-29 — Remove Homarr

## Why

The owner does not find the dashboard worth its memory. Its pod was using
351 MiB on pi5 at the time of removal.

## Decision

- `k8s/apps/homarr/` and the `homarr.anarchy.pizza` route are deleted, and the
  name is dropped from both certificates, so that renewal does not depend on
  its DNS record.
- There is no replacement dashboard.

## By hand after the merge

The root app prunes the `homarr` child `Application` and the IngressRoute.
As with [SearXNG](2026-12-28-remove-searxng.md), the `Application` has no
`resources-finalizer.argocd.argoproj.io` finalizer, so the Deployment (and its
memory use), Service, PVC and secrets stay until the namespace is deleted. On
each cluster that synced the app:

```bash
kubectl delete namespace homarr
```

This deletes the `homarr-appdata` volume and its data.

Authelia's OIDC clients are in the `authelia-identity-providers` secret, not in
git. Remove the `homarr` client from it and restart Authelia.

Remove any Homarr monitor from Uptime Kuma, and the `homarr.anarchy.pizza` DNS
record.

Older pi5 backups still hold `homarr-appdata` until retention drops them.
