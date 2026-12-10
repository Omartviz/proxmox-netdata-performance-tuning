# 10 — Backups and a restore kit that matches the server

## The gap

After all the tuning, an honest question: if the SSD died tonight, what would I lose? The answer was everything. No guest backups existed, and the host configuration built in case studies 01–09 lived only on the host.

Two separate problems:

| What | Covered by |
|---|---|
| Guests (6 LXC + 1 VM) | Proxmox `vzdump` to the NAS |
| Host configuration (tuning, Netdata, alerts, UPS, scripts, keys) | A host archive **and** a restore script |

## Guest backups

- **Transport:** NFS from the NAS ([case study 09](09-nas-memory-and-spindown.md)), restricted to the host's IP. No credentials stored on the host.
- **Mode:** snapshot, so guests keep running; `zstd` compression.
- **Schedule and retention:** every guest (`--all`, so new guests are included automatically), Sundays at 03:00, last 4 kept.

I first proposed 7 daily + 4 weekly copies. That is a reasonable default for a business, not for a home lab whose containers change a few times a month. Weekly with 4 copies gives a month of history at a fraction of the space and wakes the NAS disk once a week.

**First full run:**

| Guest | Data read | Archive |
|---|---|---|
| DNS filter | 1.2 GiB | 273 MB |
| VPN subnet router | 1.2 GiB | 304 MB |
| Password manager | 1.7 GiB | 646 MB |
| Static web server | 726 MiB | 218 MB |
| Small web app | 1.6 GiB | 441 MB |
| Lab controller | 1.3 GiB | 318 MB |
| Lab VM | 18 GiB (76% zeroes) | 1.58 GB |
| **Total** | | **≈3.8 GB in 2 min 34 s** |

Four weekly copies take about 15 GB of the NAS's 3.4 TB free.

## Host configuration

`vzdump` does not back up the host. A small script ([`restore-kit`](../../restore-kit/)) archives what the restore kit cannot recreate, or should not have to: `/etc/pve` (guest and storage definitions), network config, `/usr/local/bin`, `/opt` scripts, `/root` (shell profile and SSH keys), Netdata and NUT configuration, cron jobs. Sundays at 03:30, last 4 kept. **88 KB.**

## Failure notifications

A backup that fails silently is worse than none, because it creates false confidence. Both jobs report failures to the same Telegram bot as the Netdata alerts ([case study 07](07-telegram-alerting.md)), and stay silent on success:

- `vzdump` calls a hook script on every phase; only `backup-abort` and `job-abort` send a message.
- The host archive script reports if the NAS is not mounted or `tar` fails.

Tested by simulating a failure (`vzdump-hook.sh backup-abort snapshot 999`), which delivered the message.

## The restore kit

[`restore-kit/setup-homelab.sh`](../../restore-kit/setup-homelab.sh) rebuilds the host to the state documented in this repository, in 11 steps. All real values (Telegram token, chat ID, IPs) live in a config file that is not in the repo; [`setup-homelab.conf.example`](../../restore-kit/setup-homelab.conf.example) shows its shape.

Design rules:

- **Idempotent.** Every file is written only if its content differs, and each step prints ✔ (already correct) or ✚ (changed). On the live server a run must be all ✔.
- **Preserves state it cannot regenerate.** The NUT password is read from the existing file and reused, so re-runs do not change it.
- **Verifies at the end:** loaded alert count, UPS status, NAS storage, backup job.

**Tested in three scenarios** with stubbed system commands, before running it on the server:

| Scenario | Result |
|---|---|
| Fresh install | All 11 steps applied, including compiling the NUT driver |
| Second run | 0 changes |
| Files recreated with the exact commands I had run by hand | 0 changes, password preserved, no service restarted |

Then on the real server: all ✔.

## What the kit caught

Its final check reported **18 of 16 alerts**. That count exposed a monitoring bug that no configuration review had found: an alert template matching more charts than intended ([case study 07, mistake 2](07-telegram-alerting.md)).

## What I got wrong

| Mistake | Consequence | Lesson |
|---|---|---|
| Ran an **old copy** of the kit after building the new one (the download had been saved as `-2.zip`) | It "restored" `ping.conf` to its older version, removing the internet ping | An idempotent script enforces whatever version you run. Check the version before running it. |
| Scheduled the backup at Sunday 03:00 | Collided with the weekly container TRIM from [case study 03](03-trim-swappiness-cron.md), also Sunday 03:00 | Moved TRIM to 04:00. Keep one list of all scheduled jobs. |

## Weekly schedule (Sundays)

| Time | Job |
|---|---|
| 03:00 | Guest backups to the NAS |
| 03:30 | Host configuration archive |
| 04:00 | TRIM of container volumes |

## Recovery from a dead SSD

1. Install Proxmox VE with the same hostname and IP; update it.
2. Plug in the UPS USB cable; run the restore kit.
3. Restore guests from the NAS storage.
4. Take anything else needed (shell profile, SSH keys, `/opt` scripts) from the latest host archive.

## Not measured

- A full restore drill on spare hardware. The kit and the backups were each tested; the end-to-end recovery time was not.
- Backup size growth over time; the first weeks will show it.
