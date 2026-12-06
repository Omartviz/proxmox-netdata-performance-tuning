# 06 — Netdata disk writes

The investigation took four steps and two wrong hypotheses. This is the case study I would show first.

## Symptom

| Moment | Whole-disk writes (`/sys/block/sda/stat`) |
|---|---|
| Before Netdata, 01:41 | 1.11 GiB/day |
| With Netdata, just restarted, dashboard open | 4.01 GiB/day |
| With Netdata, settled, dashboard closed | 3.06 GiB/day |

Roughly 2 GiB/day more. Not dangerous for the SSD (see the endurance table in the README), but a monitoring agent should not triple the write rate of the host it watches.

The first obvious suspect was Netdata's metrics database. It was not: after about 8 hours it occupied only 86 MB, and the service's own cgroup showed:

```bash
# wbytes of system.slice/netdata.service over 5 minutes
Netdata wrote 0.5 MB in 5 min -> 0.14 GiB/day
```

## Hypothesis 1: the dashboard's access log

Netdata logs every API request, and the dashboard makes dozens per second. With the dashboard closed for 30 minutes, `access.log` was 352 KB and had not been modified since. **Rejected.**

## Hypothesis 2: daytime DNS traffic

The baseline was taken at 01:41 with the household asleep; the later samples were mid-morning. The DNS-filtering container logs every query, so more people online means more writes. A plausible confounder. To test it, I measured writes per cgroup for every service and container (`scripts/cgroup-writes.sh 300`):

| cgroup | Writes |
|---|---|
| `system.slice/system-systemd\x2djournald.slice` | **3.46 GiB/day** |
| `lxc/100` (DNS filtering) | 0.39 GiB/day |
| `systemd-journald.service` (main journal) | 0.21 GiB/day |
| `rrdcached`, `pve-cluster`, `netdata` | 0.13–0.16 GiB/day each |

DNS was minor. **Rejected.** The top writer was an extra journald instance.

## The real cause: Netdata's journald namespace

Netdata 2.x sends its own logs to a dedicated journald namespace, `systemd-journald@netdata`. That namespace was the only member of the slice at the top of the list. Its writes are accounted to journald, not to `netdata.service`, which is why measuring Netdata alone showed almost nothing.

The numbers did not add up:

| | Value |
|---|---|
| Log lines written in the last hour | 75 |
| Size on disk of the namespace | 8 MiB (a single `system.journal`) |
| Bytes written by that journald since it started (cumulative `io.stat`, 9.3 h) | **0.77 GiB ≈ 1.99 GiB/day** |

Roughly 100× more data written than stored: journald was rewriting the same blocks of an 8 MiB file over and over.

Using the cumulative counter was a lucky consequence of an SSH disconnect that killed a 5-minute measurement: kernel counters survive a session, so the 9-hour average was available immediately and is more reliable than any short sample.

## Experiment = fix

If the namespace is the cause, moving it to RAM should remove the writes completely. [`config/journald@netdata.conf`](../../config/journald@netdata.conf):

```ini
[Journal]
Storage=volatile
RuntimeMaxUse=16M
```

```bash
systemctl restart systemd-journald@netdata.service
```

Journald confirmed `Runtime Journal (/run/log/journal/...netdata)`. It reported a 64M maximum rather than the configured 16M; in the worst case that is 64 MB of RAM, which is acceptable here.

| | Before | After |
|---|---|---|
| Writes by `journald@netdata`, 10 min | ≈14 MiB at the cumulative rate | **0.00 MB** |

![journald@netdata at 0% CPU in the services view](../screenshots/netdata-services-journald.png)

## Verdict

Confirmed: Netdata's **logs**, not its metrics, cost ≈2 GiB/day of writes. With volatile storage they cost nothing.

Trade-off: Netdata's own logs are lost on reboot. They remain available with `journalctl --namespace=netdata` while the host is up, which is when they would be needed to troubleshoot the agent. The system journal, the containers' logs and everything else stay on disk.

The setting is persistent across reboots; only the log contents are not.

## What I could not explain

The experiment proved **where** the writes came from, not **why** 75 lines per hour produced about 2 GiB/day. Plausible factors are journald's periodic syncs rewriting file headers and indexes, and filesystem journaling on top of that, but I did not isolate the mechanism. Recording that gap is more honest than inventing an explanation.

## Not measured

Total disk writes after the fix. The removed source was measured directly; the total is estimated to return to about the 1.1 GiB/day baseline. A fair check would be another night-time sample, under the same conditions as the original baseline.

## A dashboard number to be careful with

Netdata's "Total Disk Writes" gauge showed 28–38 KiB/s. It adds the physical SSD and the LVM devices on top of it, which are the same writes seen at different layers, so it overstates the real rate. All numbers in this case study come from `sda` and from cgroups.
