# 2026-12-31 — Fix the landing page's 403

## What broke

After the [landing page](2026-12-31-add-landing-page.md) merged, its pod never
became ready: the server answered 403 for `/` and `/index.html`.

static-web-server 2.44.4 does not follow symlinks by default
(`SERVER_DISABLE_SYMLINKS`), and a ConfigMap mounted as a directory serves its
files through symlinks. The check before the merge used plain files, so it did
not show this.

## Decision

Mount only the file, with `subPath: index.html`, and leave the symlink
protection on. A `subPath` mount never updates in place; an edit still reaches
the page because the chart's `checksum/configMaps` annotation replaces the pod.

## Checked

A temporary pod on pi5 with the same image, security settings and this mount
answered 200 with the full page.
