# Single sign-on: three patterns, by what the app supports

Authelia is backed by LLDAP (LDAP identity store, cluster-internal only,
reachable for administration via `kubectl port-forward` or the Tailscale
Kubernetes Operator — never exposed on the public Traefik path) and is
itself also configured as an OIDC provider. Which pattern an app gets
depends on what it natively supports:

| Pattern | How it works | Apps using it |
|---|---|---|
| **Forward-auth gate** | Traefik calls Authelia before every request; the app itself has no auth (or its own login is disabled) | Dozzle, Uptime Kuma, SearXNG |
| **Header-auth SSO** | Authelia forwards a trusted header (`Remote-User`/`Remote-Email`); the app trusts it directly — real single login | FreshRSS, Calibre-web, Open WebUI |
| **Native OIDC** | The app talks to Authelia's OIDC endpoints itself; no forward-auth middleware needed | Vikunja, Homarr, Matrix (alongside native accounts — see `k8s/apps/matrix-synapse/values.yaml`) |

## Header-auth is only as safe as the network path

A header-auth app believes whoever sends it `Remote-User`. Authelia sets
that header only for requests that come through Traefik, so the app must
not be reachable any other way.

**Calibre-Web** ignores the header unless the sender's address is on its
trusted-proxy list, and sign-in through Authelia does not work without
this setting. It is stored in `/config/app.db`, not in git, so set it again
if that volume is rebuilt. The value on pi5 is:

```text
127.0.0.1,::1,10.42.0.0/24,::ffff:10.42.0.0/120
```

The `::ffff:` entry is required because requests arrive as IPv4-mapped
addresses (`::ffff:10.42.x.x`). The list covers every pod on the node, not
just Traefik, so the list alone protects nothing. What makes it safe is
`k8s/apps/calibre-web/networkpolicy.yaml`, which lets only the Traefik pods
connect to port 8083. Do not remove that policy while the setting is in
place.

The policy does not stop the node itself: processes on the host and
`hostNetwork` pods can still connect, and so can `kubectl port-forward`.

**FreshRSS** trusts the header from any address in `TRUSTED_PROXY`
(`10.42.0.0/16`, the whole pod network), set in
`k8s/apps/freshrss/values.yaml`. `k8s/apps/freshrss/networkpolicy.yaml`
lets only the Traefik pods connect to port 80, with the same exception for
the node.

**Open WebUI has no such policy.** It trusts `Remote-Email` from any sender,
so any pod in the cluster that hosts it can sign in as another user. It
does not run on pi5.

## Roles and sessions

Access is role-based via two LDAP groups — `admins` (full access) and
`users` (deny-listed from a few apps) — not per-app allow-lists.

Apps not yet on this pattern: **Vaultwarden** (has its own native OIDC
support, not yet wired up — it is on Traefik/TLS now, just not behind
Authelia), and **LLDAP** (internal-only by design, see above).

**Session lifetime**: an un-remembered login lasts 8h, or 2h of
inactivity, whichever comes first. Ticking "Remember me" at login
extends it to 30 days and drops the inactivity timeout. Tuned in
`k8s/apps/authelia/configmap.yaml` (`session.cookies`), kept moderate
because every app sits on the public Traefik path — see
`docs/architecture_record/2026-09-10-bring-authelia-config-under-gitops.md`.

See `docs/architecture_record/2026-08-13-migrate-the-sso-critical-path.md`
and `docs/architecture_record/2026-08-13-wire-up-oidc.md` for how this was
actually built and verified.
