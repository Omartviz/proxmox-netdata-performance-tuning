# 03 — TRIM, swappiness and a cron bug

## TRIM

### Checks

```bash
lsblk -D /dev/sda                 # DISC-GRAN 4K: the SSD accepts discard
systemctl is-enabled fstrim.timer  # enabled, but it only covers the host's own filesystems
qm config 106                      # VM disks already have discard=on,ssd=1
```

The host's weekly `fstrim.timer` does **not** trim the root filesystems of LXC containers on LVM-thin. That requires `pct fstrim`.

### Change and result

```bash
for id in $(pct list | awk 'NR>1{print $1}'); do pct fstrim "$id"; done
```

| | Before | After |
|---|---|---|
| Thin pool data | 8.18% | 7.93% |
| Space returned to the pool | | **≈0.48 GB** |

### A misleading number

`fstrim` reported 2.7, 2.7, 6.1, 3.1, 14 and 2.5 GiB "trimmed", 31.2 GiB in total. That is **not** what was reclaimed. It is all the free space `fstrim` told the SSD about, including space that was already free. The container with 14 GiB "trimmed" simply has a mostly empty 16 GB disk. The real reclaim is the thin pool percentage: 0.48 GB.

### Made weekly

[`config/pct-fstrim.cron`](../../config/pct-fstrim.cron), Sundays at 04:00 (originally 03:00; moved in [case study 10](10-backups-and-restore-kit.md) so it no longer overlaps the weekly backup).

## The cron bug

My first version of that cron file was a single line calling `pct`. It looked correct. It would have failed every week without anyone noticing:

- Jobs in `/etc/cron.d` run with a minimal `PATH` (`/usr/bin:/bin`).
- `pct` lives in `/usr/sbin`.
- Output was sent to `/dev/null`, so the "command not found" would have been invisible.

Fix: declare `PATH` at the top of the cron file. Caught on review, before it ever ran.

**Lesson:** a scheduled job that discards its output needs to be correct by construction, because it will never tell you it failed.

## Swappiness

`vm.swappiness` was 60 (the default). With 16 GB free and 0 B of swap used it was not causing harm, but 60 lets the kernel push pages to swap earlier than needed on a host with this much spare RAM. Set to 10: [`config/99-swappiness.conf`](../../config/99-swappiness.conf).

## Journald limits: considered and skipped

On the Raspberry Pi in my other project I capped journald's size. Here I measured first: the whole host wrote 1.11 GiB/day. At that rate the SSD's 150 TBW rating would last about 345 years, so capping the system journal for endurance was not justified.
