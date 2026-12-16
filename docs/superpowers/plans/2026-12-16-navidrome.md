# Navidrome on pi5 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Serve the music library from pi5 at `music.anarchy.pizza`, in a browser and in phone apps.

**Architecture:** An `app-template` release with header auth behind Authelia. `/rest/` and `/ping` skip Authelia and strip every header Navidrome would trust. The Application lives in `k8s/pi5/manifests/`, so only pi5's root app sees it.

**Tech Stack:** Navidrome 0.65.0, app-template 5.3.0, Traefik 3.7.14, CrowdSec 1.8.2, Argo CD.

**Spec:** `docs/superpowers/specs/2026-12-16-navidrome-design.md`

## Global Constraints

- Deploys to pi5 only. `k8s/apps/` is also synced by anarchy-pizza.
- Music source `/mnt/storage/share/music`, mounted read-only. The copy from the laptop never deletes or moves.
- No NodePort or hostPort. Only Traefik pods may reach port 4533.
- `ND_ENABLESHARING=false`.
- No merge, no push to `main`, nothing applied to the cluster.

## Review Focus

- A client-sent `Remote-User` on any route, in any casing or behind a path trick such as `/rest/../auth/createAdmin`: rejected.
- A client-sent `True-Client-IP` or `X-Real-IP`: does not change the address the login limit and CrowdSec see.
- A username that contains `remoteAddr=`: CrowdSec still bans the sender, not the named address.
- The browser-created account, which has a generated password: the person can set their own.
- File names with non-ASCII characters: copied and counted.

---

### Task 1: Copy the music

- [ ] `robocopy C:\Users\Aaron\Music S:\music /E /COPY:DAT /DCOPY:T /XJ /FFT` (no `/MIR`, `/PURGE`, `/MOVE`). Rerun until nothing fails.
- [ ] Verify: file count and total bytes match between source and `/mnt/storage/share/music`.

### Task 2: Prove the header behaviour locally

Navidrome 0.65.0 and Traefik 3.7.14 Windows builds, in `$PANE_SCRATCH_DIR`.

- [ ] Direct from a trusted address, `Remote-User` alone signs in on `/rest/ping` (the bypass exists).
- [ ] Through Traefik with the planned middleware, the same request fails on `/rest/`, and the Review Focus header and path cases fail.
- [ ] The generated-password account can set a password, then use it on `/rest/`.

### Task 3: Manifests

**Files:**

- Create: `k8s/pi5/manifests/navidrome.yaml` (Application), `k8s/pi5/navidrome/values.yaml`, `k8s/pi5/navidrome/manifests/{networkpolicy,ingressroute}.yaml`
- Modify: `k8s/pi5/manifests/certificate.yaml`

- [ ] Env: `ND_EXTAUTH_TRUSTEDSOURCES=10.42.0.0/24`, `ND_EXTAUTH_LOGOUTURL=https://auth.anarchy.pizza/logout`, `ND_ENABLESHARING=false`, `ND_ENABLEINSIGHTSCOLLECTOR=false`, `ND_CACHEFOLDER=/cache`.
- [ ] Verify: `helm template` with app-template 5.3.0 renders one ClusterIP Service, a read-only `/music` mount, and no host ports. Commit.

### Task 4: CrowdSec sees failed phone-app logins

**Files:**

- Modify: `k8s/apps/crowdsec/values.yaml` (acquisition for `navidrome`, local parser and scenario)

- [ ] Parser matches Navidrome's `API: Invalid login` and `API: Too many failed login attempts` lines and takes `source_ip` from `remoteAddr`.
- [ ] Verify with CrowdSec 1.8.2 on real log lines from Task 2: ban after more than 5, none for successful requests, the injected-username case bans the sender. Verify `helm template`. Commit.

### Task 5: Docs and PR

- [ ] README table, `docs/architecture/single-sign-on.md`, storage and backup notes, `docs/architecture_record/2026-12-16-add-navidrome.md`, `migration_plan.md` entry.
- [ ] `npm run lint:md`, pre-commit hook passes. Push branch, open PR with the post-merge checks. Do not merge.
