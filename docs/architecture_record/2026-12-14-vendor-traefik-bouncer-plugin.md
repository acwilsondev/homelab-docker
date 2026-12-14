# Load the CrowdSec bouncer plugin from disk

## Cause

Traefik 3.7.14 downloads `experimental.plugins` from plugins.traefik.io at every
start. It tries once, with a 10 s timeout. After a boot with a late network
(pi5, first install and 2026-12-14) it logged `Plugins are disabled`, kept
running, and answered 404 on every route until someone restarted it.

Keeping the plugin storage does not help: with the archive already on disk,
Traefik still calls the registry, and fails if it cannot.

## Choice

The plugin is a local plugin, mounted from a ConfigMap that holds its source
(`scripts/vendor-traefik-plugin.sh`, pinned by commit). A start needs no network.
`abortOnPluginFailure` makes a load failure exit and retry instead of serving
without routes. The bouncer still fails closed.

Not used:

- An init container that waits for the download: it still depends on
  plugins.traefik.io, and Traefik downloads again after it.
- Persisted plugin storage: see above.
- `abortOnPluginFailure` alone: recovers by restarting, but no start works
  while plugins.traefik.io is unreachable.
- A custom image: needs a build and registry to maintain.

## What it changes

- A version change is manual: Renovate moves the pin, a person runs the script.
  Before this, Renovate did not track the plugin at all.
- The repository now carries the plugin's source. It vendors
  `golang-ttl-map`, which is GPL-3.0; its licence file is included.

## Upgrading an existing install

The root app creates the ConfigMap and the `traefik` app changes the
Deployment, and either can sync first. If the Deployment is first, the new pod
waits in `ContainerCreating`, with the old one already gone (`Recreate`), until
the ConfigMap arrives. To keep the outage to one restart, apply the ConfigMap
on each cluster before merging:

```bash
kubectl apply -f k8s/apps/traefik/plugin-configmap.yaml
```

Rollback is a revert through a pull request. The old pod template downloads the
plugin again, so it needs plugins.traefik.io.

## How it was checked

k3s v1.36.3 and the Linux `traefik:v3.7.14` image (amd64) in a throwaway WSL
distro, chart 41.7.1 rendered with this repository's values, the real
`crowdsec-bouncer` Middleware and a CrowdSec v1.8.2 LAPI. With `main`'s values
and pod internet access blocked, a restart reproduced the 404s, which stayed
after access returned. With the new values: upgrade from that broken install
with internet blocked, new pods, container restarts and a k3s restart all
served; a ban and a stopped LAPI both gave 403; rollback served; a corrupted
plugin file gave `CrashLoopBackOff` and recovered once fixed.

Not checked before merge: arm64, an Argo CD sync, and a real host reboot.
