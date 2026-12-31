# Single sign-on: three patterns, by what the app supports

Authelia is backed by LLDAP (LDAP identity store, cluster-internal only,
reachable for administration via `kubectl port-forward` or the Tailscale
Kubernetes Operator — never exposed on the public Traefik path) and is
itself also configured as an OIDC provider. Which pattern an app gets
depends on what it natively supports:

| Pattern | How it works | Apps using it |
|---|---|---|
| **Forward-auth gate** | Traefik calls Authelia before every request; the app itself has no auth (or its own login is disabled) | Dozzle, Uptime Kuma |
| **Header-auth SSO** | Authelia forwards a trusted header (`Remote-User`/`Remote-Email`); the app trusts it directly — real single login | FreshRSS, Calibre-web, Navidrome, Otter Wiki |
| **Native OIDC** | The app talks to Authelia's OIDC endpoints itself; no forward-auth middleware needed | Vikunja, Pecking Order, Matrix (alongside native accounts — see `k8s/apps/matrix-synapse/values.yaml`) |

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

**Navidrome** trusts `Remote-User` from any address in
`ND_EXTAUTH_TRUSTEDSOURCES` (`10.42.0.0/24`, pi5's pod network), on the web UI
and also on the Subsonic API, where the header alone signs in with no
password. `k8s/pi5/navidrome/manifests/networkpolicy.yaml` lets only the Traefik
pods connect to port 4533, with the same exception for the node.

Phone apps cannot do an Authelia login, so `/rest/` and `/ping` on
`music.anarchy.pizza` skip Authelia. The `strip-identity` middleware on that
route removes `Remote-User`; without it anyone on the internet could sign in as
any user. It also removes `True-Client-IP`, which Navidrome would otherwise
take as the client's address, letting a client dodge the login limit and the
CrowdSec ban. Keep both if the route changes.

`/rest/` is protected by each user's Navidrome password, Navidrome's own limit
(5 failures per 20 seconds) and CrowdSec, which reads Navidrome's log: a failed
login there is an HTTP 200, which Traefik's access log does not show as a
failure.

Accounts: the first browser visit by an Authelia user creates their Navidrome
account, and the **first account ever created is the admin**. Before any user
exists, account creation is reachable only through Authelia. The account gets a
random password; to use a phone app, set one in Navidrome under your user
settings. Deleting a user in LLDAP does not delete the Navidrome account, and
its password keeps working on `/rest/`, so delete it in Navidrome too.

**Otter Wiki** has no trusted-proxy setting at all: it believes the headers
from any sender, so `k8s/apps/otterwiki/networkpolicy.yaml` is the only thing
that stops another pod signing in as an admin. It lets only the Traefik pods
connect to port 80, with the same exception for the node.

It takes the user name from `Remote-Name`, the email from `Remote-Email` and
the roles from `Remote-Groups`: `admins` and `users` can read, edit and
upload, and `admins` can also change settings. It stores no accounts, so a
change in LLDAP applies on the next request. It splits `Remote-Groups` at
commas *and spaces*, so never give an LLDAP group a name containing the
separate word `admins` or `users` (a group `not admins` grants admin). Names
with non-ASCII characters are garbled in page history (`José` becomes
`JosÃ©`).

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
