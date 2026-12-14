# Stop Argo CD regenerating CrowdSec's LAPI secrets

Corrects [2026-08-20](2026-08-20-bring-crowdsec-under-gitops.md), which said
`lookup()` reuses the existing `crowdsec-lapi-secrets` Secret under Argo CD and
that `ignoreDifferences` covered the rest. Neither was true.

## What happened

Argo CD renders charts with `helm template`, where `lookup()` returns nothing.
Each new render of the `crowdsec` chart therefore made a new `csLapiSecret` and
`registrationToken`, and so a new `checksum/lapi-secret` annotation on the
`crowdsec-lapi` Deployment. The annotation made the app `OutOfSync`, and the
sync wrote the new Secret too: `ignoreDifferences` only changes the diff, not
what a sync applies. Merging any commit to `main` rotated the secrets and
restarted LAPI.

## Fix

In `k8s/apps/crowdsec/application.yaml`:

- `RespectIgnoreDifferences=true`, so a sync keeps the live value of every
  ignored field.
- A second `ignoreDifferences` entry for the Deployment's
  `checksum/lapi-secret` annotation.

A first install has no live objects, so it applies the rendered values. To
rotate the secrets, delete the Secret and sync, then restart `crowdsec-lapi`,
since the annotation no longer does that.

## How it was checked

Two `helm template` renders of chart 0.24.3 differ only in the two Secret keys
and the annotation. Argo CD v3.5.1's own diff and sync normalisation, run over
those two renders with one as the live state and one as the target, reports no
diff and applies objects identical to the live ones. With the previous
`application.yaml`, both objects would have been rewritten.

## Not the same problem: the agent's `user already exists`

The agent crash after a reboot (first seen on 2026-08-20) is not caused by this.
The chart's init container runs `cscli lapi register --machine <pod name>` on
every start, with no check for an existing registration. A reboot reruns it in
the same pod, and LAPI's database, which is on a volume, already has that name.
Deleting the agent pod is still the fix.
