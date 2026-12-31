# 2026-12-31 — Add a landing page at anarchy.pizza

## Why

Users had no one place that lists what they can open.

## Decision

- A static page at the bare domain, listing the apps ordinary users can open.
  Admin and internal apps are left off. `www` is not served.
- `joseluisq/static-web-server` on `app-template`, non-root, read-only root
  filesystem, no volume. The HTML is in
  [`values.yaml`](../../k8s/apps/landing/values.yaml); the chart puts a
  checksum of it on the pod, so an edit replaces the pod on sync.
- Forward-auth behind Authelia. `*.anarchy.pizza` does not match the bare
  domain and the default policy is `deny`, so one rule admits `admins` and
  `users`.
- Matrix needs nothing at the bare domain: its server name is
  `matrix.anarchy.pizza` and federation is off.

## By hand after the merge

Authelia reads its configuration only at start, and nothing restarts it when
the ConfigMap changes (as in
[the 2026-09-10 decision](2026-09-10-bring-authelia-config-under-gitops.md)).
Until it is restarted, the new page is refused:

```bash
kubectl -n authelia rollout restart deploy/authelia
```

Validate the new file with the running Authelia before merging: a bad one stops
sign-in for every app. The command is in the pull request.
