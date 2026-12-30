# 2026-12-30 — Download Bandcamp purchases nightly

## Why

New Bandcamp purchases had to be downloaded by hand. Navidrome already reads the
music share, so files put there can be played and downloaded from it.

## Decision

- BandcampSync v0.9.0 on `app-template` as a CronJob at 06:00 Denver time, after
  the backups. The always-on container was rejected: an expired cookie would
  only show in its log. A systemd service on the host would sit outside Argo CD.
- MP3 320 into `/mnt/storage/share/music/Bandcamp`. `music/Library` is
  Syncthing's and is not written to. Nothing changes in Syncthing or Navidrome.
- Runs as uid 999 with the Samba group, no root. The image's entrypoint runs
  `usermod` as root, so the job bypasses it.
- A wrapper, `k8s/apps/bandcampsync/run.py`, goes into a ConfigMap through Argo
  CD's `fileParameters`, so the file in git is the only copy. It:
  - refuses to run until the skip list names at least one item, because an
    empty list would download the whole collection, and albums already in the
    library would appear twice;
  - fails the job when items failed or the skip list could not be saved, though
    BandcampSync exits 0 then, and when it is stopped, which BandcampSync also
    treats as success;
  - reports to an Uptime Kuma push monitor.
- The cookie, which gives full access to the account, is in a Secret applied by
  hand and mounted read-only for the job's group.

## Verified

Unit tests for the wrapper, and `helm template` of chart 5.4.0 with the values
and `run.py`. Behaviour of BandcampSync was read from its v0.9.0 source. Nothing
has run on the cluster yet: the first run is in
[the setup guide](../pi5-setup.md#62-first-run).

## Consequences

- The nightly and off-site backups include the downloads, since they are in the
  share.
- Renovate opens a PR for every new image tag but never auto-merges it
  (`renovate.json`): the job holds the Bandcamp cookie, and the wrapper reads
  BandcampSync's log lines, so a release that rewords them would let item
  failures pass as success. Check both before merging.
