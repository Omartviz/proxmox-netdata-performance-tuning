# Proxmox + Netdata Performance Tuning

Measured performance tuning of a single-node Proxmox VE home server: CPU power, disk writes and monitoring overhead, before and after every change.

The point of this project is not the final configuration. It is the method: **measure, change one thing, measure again with the same command, and let the data overrule the hypothesis.** Several of my hypotheses were wrong, and they are documented here on purpose.

![Netdata service CPU before and after tuning](docs/screenshots/netdata-service-cpu-before-after.png)

*Netdata service CPU (all plugins included), from install at 01:45 to midday. The two steps down are the two tuning changes. The small rise at the end is the dashboard being open while taking these screenshots.*

---

## TL;DR

| Change | Before | After | How it was measured |
|---|---|---|---|
| CPU governor `performance` → `powersave` | 1.75 W | **1.24 W (−29%)** | RAPL package energy, 3 × 60 s |
| Netdata CPU overhead (service + plugins) | 13.05% of a core | **7.46% (−43%)** | cgroup v2 `cpu.stat`, 60 s |
| Disk writes from Netdata's log namespace | ≈2.0 GiB/day | **0** | cgroup v2 `io.stat`, cumulative and 10 min |
| `multipathd` (pulled in by a PVE upgrade, unused) | running | disabled | `multipath -ll` empty, no `mpath` devices |
| Weekly TRIM for LXC volumes | none | weekly cron | thin pool 8.18% → 7.93% on first run |
| Lab VM without desktop / USB tablet | 372 MB RAM in guest | 274 MB | CPU unchanged (see what I got wrong) |

Final state: Netdata gives per-second (now per-2-second) visibility of the host and every guest, with ML anomaly detection, for under 1% of the machine's total CPU and no extra log writes to the SSD.

---

## Environment

| | |
|---|---|
| Hardware | Dell OptiPlex 3050 AIO mainboard, display removed, in a custom 3D-printed enclosure |
| CPU | Intel Core i7-6700T (4 cores / 8 threads, 35 W TDP) |
| RAM | 20 GB DDR4 |
| Storage | Kingston KC600 256 GB SATA SSD (LVM-thin for guests) |
| Hypervisor | Proxmox VE 9.3.1, kernel 7.0.14-32-pve |
| Guests | 6 unprivileged LXC containers (DNS filtering, VPN subnet router, password manager, static web server, small web app, lab controller) and 1 VM (Linux certification practice lab) |
| Power | Portable power station acting as UPS, shared with the rest of the home network |
| Monitoring | Netdata Agent 2.13.0 (stable channel, native packages, local dashboard only, telemetry off) |

---

## Methodology

This is the part I consider most important.

**Rules**

1. One change at a time.
2. Let the system settle before measuring (10 minutes after a reboot or a service restart; 5 minutes for short checks).
3. Same command before and after. The exact commands are in [`scripts/`](scripts/).
4. Prefer kernel counters over instantaneous readings. A counter read twice gives an exact average over the window; a gauge gives one noisy sample.
5. Repeat short measurements (RAPL was taken 3 × 60 s and only trusted when the three agreed).
6. Write down what was **not** measured, so an estimate is never presented as a measurement.

**Tools**

| What | Source | Why this one |
|---|---|---|
| CPU package power | `/sys/class/powercap/intel-rapl:0/energy_uj` | The wall meter on the power station swung between 69 and 92 W because it also powers the satellite internet terminal. RAPL isolates the CPU. |
| CPU of a service and its children | cgroup v2 `cpu.stat` (`usage_usec`) | Includes every plugin process, not just the main PID. |
| Disk writes per service / container | cgroup v2 `io.stat` (`wbytes`) | Attributes writes to whoever caused them, including writes made on their behalf. |
| Disk writes for the whole SSD | `/sys/block/sda/stat` (field 7, sectors written) | Physical device only, no LVM double counting. |
| VM CPU from the host | `/proc/<qemu pid>/stat` (utime + stime) | Measures what the VM costs the host, not what the guest thinks it uses. |
| Disk throughput and IOPS | `fio`, `--direct=1` | Bypasses the page cache. |
| SSD health | `smartctl` | Wear and reallocated sectors before trusting the drive. |
| Cross-check | Netdata charts | Independent confirmation of the manual numbers. |

Full baseline: [`docs/baseline.md`](docs/baseline.md).

---

## Case studies

Each one follows the same format: hypothesis → change → result → verdict.

1. [CPU governor](docs/case-studies/01-cpu-governor.md): expected a big win, got 0.5 W. Idle C-states matter more than frequency.
2. [Unused services](docs/case-studies/02-unused-services.md): a PVE upgrade silently enabled `multipathd` on a single-SATA-disk host.
3. [TRIM, swappiness and a cron bug](docs/case-studies/03-trim-swappiness-cron.md): why `fstrim` "trimmed 31 GiB" but reclaimed 0.48 GB, and a cron job that would have failed silently every week.
4. [Lab VM diet](docs/case-studies/04-lab-vm.md): removing the desktop saved RAM but not CPU. Every idle VM has a fixed cost.
5. [Netdata CPU overhead](docs/case-studies/05-netdata-cpu.md): finding the expensive plugin with data, 13.05% → 7.46% of a core.
6. [Netdata disk writes](docs/case-studies/06-netdata-disk-writes.md): two wrong suspects before finding that Netdata's **logs**, not its metrics, cost ≈2 GiB/day.

---

## What I got wrong

These are hypotheses the data rejected. I keep them because they are the most useful part of the project.

| I expected | The data said |
|---|---|
| The CPU governor would be the biggest power saving | 0.51 W. At idle the cores are asleep in C-states most of the time, so frequency barely matters. |
| Removing the desktop and USB tablet would cut the VM's host CPU | 3.52% → 3.33% of a core, within noise. The cost is the idle VM itself (guest kernel timers, device emulation). |
| Netdata's CPU would drop once its ML models warmed up | It went from 1.95 W to 2.05 W after 7 hours. The overhead was structural, so I had to tune it. |
| Collecting every 2 s instead of 1 s would halve Netdata's remaining CPU | Only −18%. A large part of its cost does not scale with collection frequency. |
| Higher disk writes were caused by the dashboard's access log | The access log was 352 KB and untouched. |
| Then they were caused by daytime DNS traffic | The DNS container wrote 0.39 GiB/day. The real cause was Netdata's journald namespace. |
| My first baseline vs. later samples was a fair comparison | Baseline was taken at 01:41 with the household asleep; later samples were mid-morning. Different conditions, not a controlled comparison. |
| The anomaly view failed because of the phone | It fails in Safari/WebKit (which every iOS browser uses) and works in Chrome. |
| My weekly TRIM cron job was correct | `/etc/cron.d` runs with a minimal `PATH` that does not include `/usr/sbin`, so `pct` would not have been found. Fixed before it ever ran. |

---

## SSD endurance check

The KC600 256 GB is rated for 150 TBW. Host writes measured from `/sys/block/sda/stat`:

| Scenario | Writes | Years to rated TBW |
|---|---|---|
| Before Netdata (night) | 1.11 GiB/day | ≈345 |
| With Netdata, before the log fix (day) | 3.06 GiB/day | ≈125 |

Endurance was never at risk. The investigation was still worth doing because a monitoring tool should not triple the write rate of the system it monitors, and because the method transfers to systems where endurance does matter.

---

## Repository layout

```
docs/
  baseline.md              Initial measurements
  case-studies/            One file per change
  screenshots/             Netdata captures
scripts/                   Measurement scripts used throughout
config/                    The configuration files that were applied
```

## Reproduce it

All scripts are read-only measurements and need root on the Proxmox host.

```bash
sudo scripts/rapl-power.sh 60 3                          # CPU package watts, 3 samples of 60 s
sudo scripts/cgroup-cpu.sh system.slice/netdata.service  # CPU of a service incl. children
sudo scripts/disk-writes.sh sda 300                      # whole-disk write rate
sudo scripts/cgroup-writes.sh 300                        # top writers by service / container
sudo scripts/vm-cpu.sh 106 60                            # host CPU used by a VM
```

## Not measured

- RAPL after the Netdata tuning (only cgroup CPU was re-measured).
- Total disk writes after the log fix. The removed source was measured directly (≈2 GiB/day → 0); the total is estimated to return to roughly the 1.1 GiB/day baseline.
- Wall power per device. The power station meter covers the whole shelf.
