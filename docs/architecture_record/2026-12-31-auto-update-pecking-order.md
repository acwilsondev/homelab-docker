# 2026-12-31 — Let Renovate update Pecking Order

## Why

Each new build needed a hand-made pull request to change its tag. The images
were tagged only by commit hash, which has no order, so Renovate could not tell
which was newer.

## Decision

- Pecking Order now publishes a version, such as `0.4.0`, for every merge to its
  `main`, and [`values.yaml`](../../k8s/apps/pecking-order/values.yaml) pins one.
- [`renovate.json`](../../renovate.json) looks for new versions of it at any
  time instead of weekly. Minor and patch updates merge themselves, as for the
  other apps. A major version waits for a person.
- No new service or token. The cost is delay: Renovate's hosted app decides when
  it runs, so an update can take hours. To skip the wait, merge its pull request
  by hand, or tick it on the Dependency Dashboard.

## What to know

- Merging to Pecking Order's `main` is now what puts a change live.
- The app migrates its database when it starts. The last backup is then the
  nightly one, unless one is run first:
  `sudo systemctl start pi5-backup.service`.
- To go back, pin the earlier version and close Renovate's next pull request, or
  it moves forward again.
