# 2026-12-31 — Remove Otter Wiki

## Why

The owner no longer wants the wiki, the same day it was
[added](2026-12-31-add-otterwiki.md). It held only its own automatic first
page.

## Decision

- `k8s/apps/otterwiki/` and the `wiki.anarchy.pizza` route are deleted, and the
  name is dropped from the certificate, so that renewal does not depend on its
  DNS record.
- There is no replacement.

## By hand after the merge

The root app prunes the `otterwiki` child `Application`, the IngressRoute and
the NetworkPolicy. As with [Pinry](2026-12-30-remove-pinry.md), the Deployment,
Service and PVC stay until the namespace is deleted. Do it straight away:
without the NetworkPolicy, any pod can sign in to the running wiki as anyone.

```bash
kubectl delete namespace otterwiki
```

This deletes the `otterwiki` volume. There were no hand-made secrets or
Authelia client to clean up. Older pi5 backups still hold the volume until
retention drops them.
