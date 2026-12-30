# 2026-12-30 — Remove Pinry

## Why

The owner no longer wants the image board, two days after
[adding it](2026-12-28-add-pinry.md). Its pod was using 411 MiB on pi5 at the
time of removal.

## Decision

- `k8s/apps/pinry/` and the `pins.anarchy.pizza` route are deleted, and the name
  is dropped from the certificate, so that renewal does not depend on its DNS
  record.
- There is no replacement.

## By hand after the merge

The root app prunes the `pinry` child `Application` and the IngressRoute. As
with [Homarr](2026-12-29-remove-homarr.md), the Deployment, Service and PVC stay
until the namespace is deleted:

```bash
kubectl delete namespace pinry
```

This deletes the `pinry` volume: the database, the uploaded images and their
thumbnails. Copy the images out first if they are wanted.

Pinry had no secrets, Authelia client or Uptime Kuma monitor to clean up.

Older pi5 backups, local and off-site, still hold the volume until retention
drops them. Pinry was only there for a few nights, so that is about a week.
