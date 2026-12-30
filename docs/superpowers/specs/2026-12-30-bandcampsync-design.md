# Bandcamp purchases, straight to the Pi: design

Approved by the owner on 2026-12-30: "Build it, skip what I have".

## The question

**Build it, and skip albums already in the library?**

Each night the Pi checks your Bandcamp purchases and downloads new ones as
320 kbps MP3s. They go in a new `music/Bandcamp` folder next to
`music/Library`. Navidrome already reads both, so they can be played and
downloaded there.

About 1,450 library files are named like Bandcamp downloads. The tool can't
recognise them by itself, so skipping them takes a one-time match by artist and
album. You see that list before the first real download.

- **Chosen: build it, skip what I have.** Everything you own is in Navidrome
  once.
- Build it, get everything: simpler, but those albums show up twice in
  Navidrome.
- Change something: nothing is built until you say what.

## What stays the same

- Syncthing keeps sending the laptop's DJ library to the Pi, one way. No
  settings change.
- Bandcamp downloads don't reach the laptop unless you download them from
  Navidrome.

## How it's built

- BandcampSync v0.9.0 as a nightly scheduled job on the Pi's k3s, deployed from
  homelab-docker like your other apps.
- It can write only to the Bandcamp folder and its own small list of what it has
  fetched.
- Files belong to the Samba user, so the network share and Navidrome can both
  read them.
- Your Bandcamp login cookie is a cluster secret, never in git. It gives full
  access to the account.
- When the cookie expires the job fails, and Uptime Kuma tells you to replace
  it.
- Order: a dry run that lists purchases, the match against the library, one
  album as a test, then the rest.

## Approaches considered

- **Scheduled job on k3s (chosen):** fits the repo, and a failure is visible.
- **The tool's always-on container:** less setup, but an expired cookie only
  shows in its log.
- **A service directly on the Pi:** works, but sits outside Argo CD and needs
  updating by hand.

If you wait: nothing breaks. New purchases still need downloading by hand.
