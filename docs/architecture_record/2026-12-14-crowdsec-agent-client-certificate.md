# Authenticate the CrowdSec agent with a client certificate

Fixes the `user already exist` crash first seen on
[2026-08-20](2026-08-20-bring-crowdsec-under-gitops.md) and explained on
[2026-12-13](2026-12-13-keep-crowdsec-lapi-secrets.md).

## Cause

Chart 0.24.3's `wait-for-lapi-and-register` init container runs
`cscli lapi register --machine <pod name>` on every run. A reboot reruns it in
the same pod. LAPI's database is on a volume and already has that name, so it
answers 403. This is upstream
[helm-charts #252](https://github.com/crowdsecurity/helm-charts/issues/252),
still open in 0.24.3, the newest chart release.

## Choice

`tls.enabled` with the chart's default `tls.agent.tlsClientAuth`. The agent then
registers nothing: its init container only waits for LAPI, and LAPI creates a
machine entry from the certificate on first login.

Not used:

- `db_config.flush.agents_autodelete`: skips any machine that owns alerts, so a
  working agent's entry stays.
- `UNREGISTER_ON_EXIT`: does nothing on a power cut.
- `agent.extraInitContainers`: they run after the failing one.
- A patched init command (upstream pull request 266) or a cleanup CronJob:
  avoided while a chart setting does the job.

## What it changes

- LAPI serves HTTPS only, so the Traefik bouncer moved to `https`. It does not
  verify the certificate, because the CA is in another namespace. It was plain
  HTTP before.
- Auto-registration is off. The registration token no longer adds machines.
- The CA is ours (`k8s/crowdsec-pki`), 10 years; the certificates last 5 and
  renew a year early. The chart's own CA lasts 90 days, and the agent reads its
  certificate only at startup.
- Whoever can read the `crowdsec-agent-tls` Secret can act as an agent, from any
  pod. Revoking it means replacing the CA.
- The agent's machine name is now `CrowdSec Agent@<pod IP>`, so each new pod IP
  leaves an entry behind. `cscli machines prune` clears them.

## Upgrading an existing install

The first version of this change took pi5 down: LAPI crash-looped and, with the
bouncer failing closed, every app answered 403. Restoring `main` recovered it.
Two things on LAPI's config volume caused it, neither present on a fresh install:

- `local_api_credentials.yaml` keeps LAPI's login and password. With client
  certificates on, the chart's start script adds the certificate paths beside
  them and never removes them, and CrowdSec refuses both: `user/password
  authentication and TLS authentication are mutually exclusive`. The LAPI pod
  runs a log processor too (the script ignores `DISABLE_AGENT`), so this stops
  LAPI, not only `cscli`.
- While TLS is off, the same script deletes `api.server.tls` from `config.yaml`,
  the image's `agents_allowed_ou` and `bouncers_allowed_ou` with it, and never
  puts them back. LAPI then refuses its own agent's certificate: `client
  certificate OU [agent-ou] doesn't match expected OU []`.

So `lapi.extraInitContainers` removes the login and password, and `lapi.env`
sets `AGENTS_ALLOWED_OU` and `BOUNCERS_ALLOWED_OU`. No manual step. The init
container is a one-line `sed`, the one patch here that no setting replaces.

## How it was checked

`helm template` of chart 0.24.3, then the `crowdsecurity/crowdsec:v1.8.2` Linux
image (amd64) in a throwaway WSL distro. Each pod's init containers, commands,
env and mounts came from the rendered manifests, with volumes kept between runs
and certificates made with `openssl`. It reproduced the `user already exist` and
`mutually exclusive` failures, then passed: upgrade from a `main` install, with
and without the failed first attempt in between, reboots, rollback, a second
upgrade, and a fresh install.

The first version was checked with Windows builds and LAPI started with
`-no-cs`, which the pod never passes, so it missed both faults.

Not checked before merge: an Argo CD sync, cert-manager and kubelet, the
Traefik bouncer against the Linux image (it passed against the Windows one),
and a real reboot.
