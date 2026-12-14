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

## One manual step on an existing install

LAPI's own `local_api_credentials.yaml` is on a volume and keeps its login and
password next to the new certificate paths. LAPI serves normally, but `cscli`
commands that call the API (`decisions`, `alerts`, `lapi status`) fail with
`mutually exclusive` until they are removed:

```bash
kubectl exec -n crowdsec deploy/crowdsec-lapi -- \
  sed -i -E '/^(login|password):/d' /etc/crowdsec/local_api_credentials.yaml
```

## How it was checked

`helm template` of chart 0.24.3, and a local run of the CrowdSec 1.8.2 and
Traefik 3.7.14 Windows builds with bouncer plugin v1.7.1: the old register
call failed with the 403, a certificate login worked repeatedly and across a
LAPI restart, a certificate from another CA or OU was refused, and the bouncer
allowed and banned over HTTPS. Not checked before merge: a sync on a cluster,
cert-manager issuing the certificates, and a real reboot.
