# Let Argo CD on pi5 manage the certificate

Decided 2026-12-16. Replaces "The certificate is not synced" in
[Prepare pi5 as the next host](2026-12-13-prepare-pi5-cluster.md).

## Why

The certificate was kept out of the sync only while DNS and the router pointed
at anarchy-pizza. It was applied to pi5 by hand at cutover, which left a live
object that git did not manage.

## Decisions

- **The file is in `k8s/pi5/manifests/`**, with the same `metadata` and `spec`,
  so that Argo CD adopts the live object without a reissue.
- **A pi5 the router does not point at excludes it.** For a fresh install or a
  rehearsal, the runbook adds a directory exclude to the root app as it applies
  it. A second root app file for this would drift from the real one.

## Verification

`kubectl diff` of the file against the live object on pi5, before the move,
reported no difference. The patch command in the runbook was run on pi5 with
`kubectl patch --local`, which changes nothing. Not checked: a fresh install or
rehearsal with the exclude.
