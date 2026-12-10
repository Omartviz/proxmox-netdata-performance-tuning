# 09 — A NAS that could not sleep

## Context

The backup target for this project is a Synology DS220j: an entry-level two-bay NAS with **484 MB of usable RAM** and a single 4 TB WD Red (WD40EFAX, 5400 rpm, SMR). Before using it as a backup destination I wanted to know how healthy it was. Its web interface felt sluggish, and DSM's hibernation log showed the disk waking up all the time.

Everything below was measured on the NAS itself over SSH, from DSM's own logs and kernel counters.

## Baseline

From 36 days of `scemd.log` (DSM's disk hibernation events):

| Metric | Value |
|---|---|
| Disk wake-ups | 596 (≈16 per day, spread evenly day and night) |
| Median sleep before waking | 32 min |
| Wake-ups after sleeping less than 10 min | 144 |
| Swap in use, on the same HDD | 296 MB |
| RAM available | 127 MB of 484 |

Two findings that mattered more than power:

- **The NAS had no redundancy.** A single disk in a one-member RAID. The household's photo backups existed in one place.
- **It was out of memory.** Over half of its RAM worth of pages lived in swap on the HDD, so ordinary activity read from a sleeping, slow, SMR disk.

## Step 1: find the culprit, not a suspect

My first attempt was to correlate wake-ups with whatever other log lines appeared just before them. It pointed at Synology's Support Service, but for a worthless reason: that service logged constantly, so it correlated with everything. A test that cannot come out negative proves nothing.

So I used DSM's own hibernation debug mode for one afternoon. It records every block-level read and write with the process that caused it. Three wake-ups happened in that window, and all three had the same cause:

| Wake-up | Process | What it did |
|---|---|---|
| 17:22 | `synomibgrpcclient` | Read from swap (`md1`) |
| 17:54 | `synomibgrpcclient` | Read from swap |
| 18:38 | `synomibactiononlineupdater` | Read from swap |

Both belong to Synology's Support Service, which retries a connection to Synology's servers every 30–45 minutes. Its memory had been swapped out to the disk, so every retry woke the disk to read it back. Disabling remote support in the UI did not stop these processes; only stopping the package did.

**A trap of its own:** the debug mode writes heavily. It produced about 12 MB of logs in 9 minutes, which keeps the disk awake and invalidates the measurement it exists for. It also survived a reboot. I turned it off with DSM's own config tool and confirmed the logs stopped growing:

```bash
synosetkeyvalue /etc/synoinfo.conf enable_hibernation_debug no
```

## Step 2: free memory

Everything the household does not use went away. The only requirement is the iPhone photo backup app and USB Copy.

| Action | Items |
|---|---|
| Uninstalled | Active Insight, Text Editor |
| Stopped (DSM does not allow uninstalling them) | Support Service, Universal Search, Storage Analyzer, SAN Manager |
| Disabled | SNMP, QuickConnect (remote access goes through Tailscale), device analytics, WS-Discovery, SMB transfer log |

Packages DSM refuses to uninstall are stopped by a boot-time task, so they stay stopped after reboots and updates.

## Step 3: compress memory instead of swapping to disk

The DSM kernel includes the `zram` module but does not use it. A compressed swap device in RAM with higher priority than the disk swap means pages leave RAM without touching the HDD.

The boot task went through four versions, each fixing something measured in the previous one:

| Version | Change | Swap on HDD after boot |
|---|---|---|
| 1 | Stop packages, create a 192 MB zram **at the end** | 189 MB: DSM filled the disk swap during the first two minutes of boot, before zram existed |
| 2 | Create zram **first** | 38 MB: zram absorbed boot, then filled up |
| 3 | 256 MB zram, based on the measured compression | 26 MB |
| 4 | Plus: empty the HDD swap 3 minutes after boot, only if free RAM exceeds what must be moved by 100 MB | **0 MB** |

Measured compression with `lzo` (the kernel has no `lz4`): **171 MB of pages stored in 43 MB of RAM, 4.0×**. After a full night zram was full and 8.8 MB had overflowed to disk again, so the final size is 320 MB.

The script: [`config/nas/zram-boot-task.sh`](../../config/nas/zram-boot-task.sh).

## Step 4: a tracer that does not wake what it watches

Hibernation debug mode was too heavy to leave running overnight. I wrote a small tracer instead: every 10 s it compares the disk's I/O counters, and when they change it logs which processes read, wrote or swapped in, plus the network connections open at that moment. It writes **only to `/tmp`**, which is RAM, so it does not wake the disk itself. Verified: after its own binaries were cached, its read count stayed at zero.

[`scripts/nas-io-tracer.sh`](../../scripts/nas-io-tracer.sh)

It answered three questions:

- **The new NFS mount and the NUT client do not wake the disk.** Both connections stay open permanently, and the disk still slept for hours with them.
- **A wake-up 16 seconds after falling asleep** was `scemd`, the hibernation daemon itself, reading its own pages from disk swap to log the event. That is what led to version 4 of the boot task.
- **What remains** is legitimate: the Photos server (`node`, Synology Photos' backend), a real power outage at 07:45 ([case study 08](08-ups-nut-ecoflow.md)), my own admin sessions, and DSM's internal log rotation.

## Results

Night window 21:15–09:00 (705 min), same disk, same household:

| | Before (average of 35 nights) | Night 1 | Night 2 (all fixes) |
|---|---|---|---|
| Wake-ups | 7.7 | 8 | 7 |
| Time asleep | 376 min (53%) | 455 min (64%) | **478 min (68%)** |
| Longest sleep | — | 2 h 39 min | **2 h 55 min** |
| Ultra-short sleeps (seconds) | frequent | 16 s, 7 min, 11 min | **none** |

| | Before | After |
|---|---|---|
| Swap on HDD | 296 MB | **0 MB** |
| RAM available | 127 MB | 121–167 MB, plus 320 MB compressed swap |
| Web interface | sluggish | responsive |

## What I got wrong

| I expected | The data said |
|---|---|
| Removing Support Service would bring night wake-ups close to zero | The count barely moved (7.7 → 7). What changed was the **quality** of sleep: longer periods and no wake-ups seconds after sleeping. |
| An iPhone could not be waking the NAS at night because internet is cut | The cut only blocks internet; the local network keeps working, so a phone on Wi-Fi can still reach the NAS. |
| The first zram setup would keep swap off the disk | The boot order was wrong: DSM's startup burst came before zram existed. |

## Verdict

The disk now sleeps longer, the NAS responds faster, and nothing in its memory lives on the HDD. Wake-up count was the wrong target: at ~3,000 per year against a disk with 2,319 starts in total, wear was never the issue. The memory pressure was.

## Not measured

- Power draw of the NAS before and after. The power station's meter covers the whole shelf.
- The remaining internal DSM wake-ups (log rotation at 01:02 and 02:35). Fixing them would mean modifying DSM itself, which updates would revert.
