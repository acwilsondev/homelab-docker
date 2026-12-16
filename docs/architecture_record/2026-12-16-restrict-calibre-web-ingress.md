# 2026-12-16 — Let only Traefik reach Calibre-Web

## Why

For Authelia sign-in to work, Calibre-Web 0.6.27 on pi5 must be told which
addresses may send `Remote-User`. The list was set to the node's whole pod
network, so any pod could sign in as any library user.

## Decision

A NetworkPolicy (`k8s/apps/calibre-web/networkpolicy.yaml`) allows ingress
to port 8083 only from the Traefik pods. A narrower trusted list is not an
option: Traefik's pod address changes whenever the pod is recreated.

## Checked before the change (read-only, on pi5)

- Uptime Kuma and Homarr refer to Calibre-Web by its public URL, so their
  requests go through Traefik. No ConfigMap or Deployment refers to the
  in-cluster service.
- k3s enforces NetworkPolicy with its built-in kube-router controller, which
  was already running Argo CD's policies. It always accepts traffic from the
  pod's own node, so kubelet traffic is not affected.
- The API server accepted the manifest in a server-side dry run.

Enforcement against another pod can only be tested once the policy is live.

## Not changed

FreshRSS has the same exposure, and so does Open WebUI wherever it runs. See
[single sign-on](../architecture/single-sign-on.md).
