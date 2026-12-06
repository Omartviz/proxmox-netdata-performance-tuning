# Baseline

Measured on 6 Dec 2026 around 01:15, after upgrading to Proxmox VE 9.3.1 / kernel 7.0.14-32-pve and rebooting, before any tuning and before installing Netdata. The host had been idle for 10 minutes.

## Pre-checks

| Check | Result |
|---|---|
| SSD health (`smartctl`) | PASSED, 100% remaining life, 0 reallocated sectors, 467 power-on hours, 32 °C |
| Root filesystem | 29 GB free of 37 GB |
| LVM-thin pool | 8.18% data, 2.25% metadata |
| Swap | 0 B used of 7.5 GiB |
| Failed systemd units | none |

Why the upgrade came first: 234 packages were pending, including a new kernel. Upgrading after the baseline would have changed the conditions between "before" and "after".

## Idle state

| Metric | Value |
|---|---|
| CPU | 99–100% idle (`vmstat 5 6`, first line ignored because it is the average since boot) |
| RAM used | 2.6 GiB of 19.3 GiB |
| CPU package temperature | 36–38 °C (high threshold 84 °C) |
| CPU frequency driver | `intel_pstate`, governor `performance`, EPP `performance` |
| Core frequencies at idle | 5 of 8 threads between 3.4 and 3.6 GHz, 3 at 800 MHz |
| CPU package power (RAPL) | **1.76 / 1.75 / 1.74 W** (3 × 60 s) |
| Host disk writes | **1.11 GiB/day** (3.9 MiB in 5 min, at 01:41) |
| journald disk usage | 167.5 MB |

## Disk (fio, 1 GiB file, `--direct=1`, 30 s each)

| Test | Result | vs. datasheet |
|---|---|---|
| Sequential read, 1 MiB blocks, QD16 | 465 MiB/s (488 MB/s) | 89% of 550 MB/s |
| Sequential write, 1 MiB blocks, QD16 | 461 MiB/s (483 MB/s) | 97% of 500 MB/s (256 GB model) |
| Random 4K, 70/30 read/write, QD32 | 25.8k + 11.1k = **36.9k IOPS** | |

The drive performs as specified; sequential throughput is capped by SATA. CPU temperature rose only 2 °C during the disk tests.

## Guests

| Guest | Disk used / allocated |
|---|---|
| CT 100 DNS filtering | 1.7 / 4 GB |
| CT 101 VPN subnet router | 1.3 / 4 GB |
| CT 102 password manager | 1.8 / 8 GB |
| CT 103 static web server | 0.9 / 4 GB |
| CT 104 small web app | 1.9 / 16 GB |
| CT 105 lab controller | 1.5 / 4 GB |
| VM 106 lab VM | 16 GB disk + 2 × 1 GB, 2 GB RAM |
