# 2026-12-16 — Add Navidrome on pi5

## Why

To listen to the music library from anywhere, in a browser and in phone apps.
Tailscale only (nothing new public) and website only (no phone apps) were
considered and not chosen. Design:
[spec](../superpowers/specs/2026-12-16-navidrome-design.md).

## Decision

- Navidrome 0.65.0 on `app-template`, at `music.anarchy.pizza`.
- pi5 only. anarchy-pizza syncs all of `k8s/apps/`, and its root app is applied
  by hand, so an exclusion there would not take effect on merge. The app is in
  `k8s/pi5/navidrome/`, with its `Application` in `k8s/pi5/manifests/`.
  Renovate does not watch these paths: update the version by hand.
- Header auth behind Authelia for the web UI. `/rest/` and `/ping` skip Authelia.
- A NetworkPolicy, header stripping, no share links, no usage reporting
  (`ND_ENABLEINSIGHTSCOLLECTOR`).
- A CrowdSec parser and scenario. The design assumed CrowdSec already blocked
  repeated bad logins, but a failed Subsonic login is an HTTP 200 and the only
  hub parser for Navidrome reads the web login, which is behind Authelia here.
  The change is in `k8s/apps/crowdsec/values.yaml`, shared with anarchy-pizza,
  where it matches no pod.

## Checked before the change

With the Navidrome 0.65.0, Traefik 3.7.14 and CrowdSec 1.8.2 Windows builds on a
laptop, using the same middleware, parser and scenario:

- `Remote-User` alone, sent straight to Navidrome from a trusted address, signs
  in on `/rest/`. Through Traefik with `strip-identity` it does not, in any
  casing, repeated, or listed in `Connection`.
- Paths such as `/rest/../auth/createAdmin` do not get around Authelia.
- Client-sent `True-Client-IP`, `X-Real-IP` and `X-Forwarded-For` do not change
  the address Navidrome limits and logs.
- The account created from the header can set a password, which then works on
  `/rest/`.
- CrowdSec bans an address after more than five failed logins, not for five or
  fewer, and a username containing `remoteAddr=` does not redirect the ban.

A list of alternatives, `(?:a|b)`, in the grok pattern made CrowdSec put the
wrong text in `source_ip`, so the messages are matched by a filter instead.

Not checked before the merge: the NetworkPolicy, the certificate and the real
Authelia, which need the cluster.
