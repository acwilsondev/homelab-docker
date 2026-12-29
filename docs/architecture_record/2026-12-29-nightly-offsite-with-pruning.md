# 2026-12-29 — Nightly off-site backups that prune themselves

## Why

The off-site copy ran weekly, copied only the newest snapshot, and was pruned by
hand. On 2026-12-27 it failed when pi5 lost DNS. Nothing reported it, and the
last good copy was two weeks old and missed about 95 GB of newer data.

## Decision

- `pi5-offsite.sh` runs every night at 04:30 and keeps the same restore points as
  the local backup: 7 daily, 4 weekly, 6 monthly.
- It copies every local snapshot from the last 7 days that the bucket does not
  have, so a failed night is filled in by the next good one.
- **pi5's key may now delete, inside `pi5/` only.** Before, it could only add. So
  someone who breaks into pi5 can now delete the off-site copy too. What is left
  is the bucket's soft delete, which keeps deleted objects for 7 days.
- Pruning uses `--repack-cacheable-only`: it never downloads file data, because
  Coldline bills reads. Some unused data stays in the bucket as a result.
- Every backup job reports its result to a push monitor in Uptime Kuma, from
  systemd's `ExecStopPost`. A job that does not run at all is noticed too,
  because its monitor hears nothing.

## Limits

Uptime Kuma runs on pi5. If pi5 itself is down, no alert is sent.
