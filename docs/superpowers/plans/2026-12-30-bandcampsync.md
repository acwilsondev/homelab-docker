# BandcampSync on pi5 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Each night pi5 downloads new Bandcamp purchases as 320 kbps MP3s into a folder Navidrome already reads.

**Architecture:** An Argo CD app `bandcampsync` (app-template) runs a CronJob on the upstream image. A small Python wrapper, mounted from a ConfigMap, starts the upstream service once, decides whether it really succeeded, and reports to an Uptime Kuma push monitor. Syncthing, Navidrome and the laptop are not changed.

**Tech Stack:** k3s, Argo CD, bjw-s app-template 5.4.0, ghcr.io/meeb/bandcampsync v0.9.0, Python 3 standard library.

**Spec:** the design page attached beside this plan (`bandcamp-to-pi-design.html`), approved by the owner on 2026-12-30: "Build it, skip what I have".

## Global Constraints

- Downloads: `/mnt/storage/share/music/Bandcamp`, format `mp3-320`. Never write in `/mnt/storage/share/music/Library` (Syncthing owns it).
- Runs as uid 999, gid 983 (`sambanas`), umask 0002, no root, no added capabilities, no privilege escalation.
- Secret `bandcampsync-secrets` in namespace `bandcampsync`, keys `cookies.txt` and `KUMA_TOKEN`, is applied by hand. It never appears in git or in logs.
- The repo is public: no tokens, cookies or personal data in files, commits or the PR.
- Pushing to `main` deploys. Work on a branch, open a PR, never merge.
- Do not touch the live cluster or pi5. The orchestrator does Task 3.

## Facts about BandcampSync v0.9.0 (read from its source)

- The image's entrypoint runs `usermod` as root; bypass it and run `bandcampsync-service` directly. It reads its settings from environment variables.
- With `EXIT_AFTER_RUN=1` an authentication failure exits non-zero. A failure of single items does **not**: it only logs `Sync completed with N error(s):` and exits 0.
- A missing ignore file is created blank, even in a dry run. A blank one on the first real run would download the whole collection.
- It rewrites the ignore file after each download, with a temp file beside it, so that folder must be writable.
- `TEMP_DIR` must exist. It holds the zip and its unpacked files.

## Review Focus

- First run before the skip list exists: must refuse, not download everything. (Task 1)
- Expired cookie: job fails and Kuma goes down. (Task 1)
- One album fails and the rest work: job fails, though the tool exits 0. (Task 1)
- Kuma unreachable: a good sync must not be reported as failed; log a warning. (Task 1)
- Data disk not mounted: the pod must not start and fill the SD card (`hostPathType: Directory`). (Task 2)

---

### Task 1: The wrapper

**Files:**

- Create: `k8s/apps/bandcampsync/run.py`, `k8s/apps/bandcampsync/tests/test_run.py`

The root app recurses `k8s/apps` for manifests only, so `.py` files there are ignored. Confirm that against how `k8s/apps` is read; if it is not so, move both files outside it.

**Interfaces:**

- Produces: `run.py`, started as `python3 /scripts/run.py`; reads env `IGNORES_FILE`, `DRY_RUN`, `KUMA_URL`, `KUMA_TOKEN`. Exit code 0 or 1.
- `main(env: dict, command: list[str], opener=urllib.request.urlopen) -> int`

- [ ] **Step 1: Write failing tests** (unittest, stdlib; `command` is a stub `[sys.executable, "-c", ...]`):
  - `test_success_reports_up`: stub exits 0 -> returns 0; one request to `<KUMA_URL>/api/push/<token>` with `status=up`
  - `test_nonzero_exit_reports_down`: stub exits 1 -> returns 1; `status=down`
  - `test_item_errors_report_down`: stub prints `Sync completed with 2 error(s):`, exits 0 -> returns 1; `status=down`
  - `test_refuses_without_ignore_file`: no ignore file -> returns 1; stub never started (assert a marker file is absent); `status=down`
  - `test_dry_run_leaves_ignore_file_alone`: `DRY_RUN=1`, no ignore file -> stub runs with `IGNORES_FILE` set to a temp path, the original path still does not exist, no Kuma request
  - `test_dry_run_uses_existing_ignores`: `DRY_RUN=1` with an ignore file -> the temp copy has the same content
  - `test_kuma_down_does_not_fail_sync`: opener raises `URLError`, stub exits 0 -> returns 0
  - `test_token_never_printed`: opener raises an error whose text contains the URL -> captured output does not contain the token
- [ ] **Step 2: Run** `python -m unittest discover -s k8s/apps/bandcampsync/tests -v`. Expected: fails, no module `run`.
- [ ] **Step 3: Implement.** Set umask 0002, merge the child's stdout and stderr, and print each line as it arrives. Pass SIGTERM on to the child.
- [ ] **Step 4: Run the same command.** Expected: all pass.
- [ ] **Step 5: Commit.**

### Task 2: The app, its docs, and the PR

**Files:**

- Create: `k8s/apps/bandcampsync/application.yaml`, `values.yaml`, and whatever delivers `run.py` as a ConfigMap
- Create: `docs/architecture_record/2026-12-30-bandcampsync.md`; add it to the index in `migration_plan.md`
- Create: `docs/superpowers/specs/2026-12-30-bandcampsync-design.md` (the design, as Markdown) and `docs/superpowers/plans/2026-12-30-bandcampsync.md` (this plan)
- Modify: `docs/pi5-setup.md` (secret list and count, the secret's creation, the Kuma monitor, first-run steps, replacing an expired cookie), `docs/architecture/storage-tiers.md`, and the app list in `README.md` if it has one

**Interfaces:**

- Consumes: Task 1's `run.py`
- Produces: CronJob `bandcampsync` in namespace `bandcampsync`; PVC holding `/config/ignores.txt`; Secret name and keys as in Global Constraints

`run.py` must have one source of truth. Prefer a method that embeds the file at render time. If the repo's pattern forces a copy inside YAML, add a test that fails when the copy differs.

- [ ] **Step 1: Write the manifests** with these values:
  - CronJob: schedule `0 6 * * *`, time zone `America/Denver` (backups run at 03:00, and the Sunday check at 05:00), `concurrencyPolicy: Forbid`, `backoffLimit: 0`, `restartPolicy: Never`, `activeDeadlineSeconds: 43200`
  - Image `ghcr.io/meeb/bandcampsync:v0.9.0`, command `python3 /scripts/run.py`
  - Env: `EXIT_AFTER_RUN=1`, `FORMAT=mp3-320`, `COOKIES_FILE=/secrets/cookies.txt`, `IGNORES_FILE=/config/ignores.txt`, `DIRECTORY=/downloads`, `TEMP_DIR=/tmp`, `HOME=/tmp`, `TZ=America/Denver`, `KUMA_URL=http://uptime-kuma.uptime-kuma.svc.cluster.local:3001`, `KUMA_TOKEN` from the Secret
  - Mounts: `/config` PVC 1Gi; `/downloads` hostPath with `hostPathType: Directory`; `/tmp` emptyDir with a 10Gi limit; `/secrets` the Secret's `cookies.txt`, read-only and readable by gid 983 only
  - No Service, no ingress, service account token not mounted
- [ ] **Step 2: Render** `helm template` with chart 5.4.0 and check the output has every value above. `helm` is not on the laptop's PATH: use a downloaded binary in `$PANE_SCRATCH_DIR`. Paste the rendered CronJob into the status file.
- [ ] **Step 3: Write the docs.** The first-run steps are Task 3's, as commands.
- [ ] **Step 4: Run** the unit tests, `npm run lint:md` and the gitleaks hook. Expected: all clean.
- [ ] **Step 5: Commit, push, open a PR.** Do not merge.

### Task 3: First run (orchestrator, with the owner)

- [ ] Create `/mnt/storage/share/music/Bandcamp`, group `sambanas`, mode 2775. Create the Kuma push monitor and the Secret.
- [ ] Merge, after the owner approves. Argo CD syncs. The job cannot download yet: there is no `ignores.txt`.
- [ ] Dry run: a Job made from the CronJob with `DRY_RUN=1`. Save the list of purchases with their ids.
- [ ] Match purchases against the artist, album and title tags of the laptop library, and count the local tracks per match, so an album with only a few tracks present is flagged and not silently skipped.
- [ ] **The owner approves the skip list.** Then write it to `/config/ignores.txt`.
- [ ] Test run with `UNTIL_DATE` set so only the newest missing purchase is fetched. Check: 320 kbps, owner 999:983, visible in Navidrome, monitor up.
- [ ] Full run. Check the counts against the list, and that `Library` is unchanged.
