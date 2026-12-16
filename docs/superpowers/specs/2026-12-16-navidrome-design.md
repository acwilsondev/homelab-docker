# Navidrome on pi5: design

Approved 2026-12-16. Listen to the music library from anywhere, in a browser and
in phone apps, at `music.anarchy.pizza`.

## What it does

- Browser: the usual Authelia login, no second sign-in.
- Phone app: username and a password set once inside Navidrome. CrowdSec blocks
  repeated bad attempts.
- Share links are off.

## Music

- The `Library` folder of the laptop's Music folder (about 95 GB) is copied once
  to `S:\music\Library` (`/mnt/storage/share/music`). The approved design said
  the whole Music folder; the person narrowed it to `Library` during the build.
  The originals are not touched. There is no sync:
  new music is copied into `S:\music`.
- Navidrome can read the files but not change them.
- The share backups, including the Google Cloud copy, cover it. The first upload
  takes hours and may make one nightly backup fail.

## Shape

- A new app deployed to pi5 only, on the same chart as Calibre-web, with the
  Navidrome version pinned. Its database is a small volume the backups pick up.
- `music.anarchy.pizza` is added to the certificate. DNS already covers it.
- Only Traefik may connect to Navidrome. Routes that skip Authelia (`/rest`,
  `/ping`) strip the login header.
- First-run admin creation must not be claimable by a stranger.
- Uptime Kuma monitors `https://music.anarchy.pizza/ping` with the existing
  alerts.

## Done means

A song plays in the browser and through the phone-app interface, a forged login
header from outside is rejected, and the Kuma monitor shows Up.

## Not included

Automatic sync, new playlists or tag cleanup, DJ software data as playlists.
