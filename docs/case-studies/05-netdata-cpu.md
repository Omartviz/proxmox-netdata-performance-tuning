# 05 — Netdata CPU overhead

## Why Netdata on this host

This homelab had no monitoring at all. Netdata fit the requirements: no configuration needed, per-guest metrics through cgroups, and built-in ML anomaly detection. (At work I use Zabbix for fleet monitoring; that is a different job: many hosts, SNMP, alert routing. See my other repository.)

## Install

```bash
curl -fsSL https://get.netdata.cloud/kickstart.sh -o /tmp/kickstart.sh
sh /tmp/kickstart.sh --stable-channel --disable-telemetry --native-only --disable-cloud --non-interactive
```

- Version 2.13.0 from native Debian packages, 24 packages, 734 MB on disk.
- The installer warned "Cloud cannot be disabled". No claim token was given, so the agent is not linked to any account and the dashboard is local only.
- RAM: 2603 → 2804 MB used (+201 MB).

## First surprise: it did not settle

| Moment | RAPL CPU package |
|---|---|
| Before Netdata (powersave) | 1.24 W |
| Netdata just installed | 1.95 W |
| 7 hours later | 2.05 W |

I had assumed the first measurement was inflated by ML model training at startup. It was not: the overhead stayed.

## Finding the cause

CPU of the whole service, including all plugin processes, from cgroup v2:

```bash
scripts/cgroup-cpu.sh system.slice/netdata.service 60
# 13.05% of a core
```

Per process (lifetime average from `ps`):

| Process | CPU |
|---|---|
| `netdata` (core, includes ML) | 4.8% |
| **`apps.plugin`** | **3.8%** |
| `go.d.plugin` | 0.5% |
| everything else | < 0.5% combined |

`apps.plugin` reads every process on the system every second to build per-application charts. Important detail: it is **not** what provides the per-container view. That comes from cgroups, inside the core agent. So it could be slowed down without losing what I needed.

## Changes, one at a time

[`config/netdata.conf`](../../config/netdata.conf)

| Step | Setting | Netdata service CPU | Change |
|---|---|---|---|
| Default | everything every 1 s | 13.05% of a core | |
| 1 | `[plugin:apps] update every = 5` | 9.15% | −30% |
| 2 | `[db] update every = 2` | **7.46%** | −18% |

Total: **−43%**. Of the 8-thread CPU, Netdata went from 1.6% to 0.9%.

Verification that each change took effect:

```bash
ps -eo cmd | grep "[a]pps.plugin"                                    # ... apps.plugin 5
curl -s "http://localhost:19999/api/v1/chart?chart=system.cpu" | grep update_every  # 2
```

## Cross-check with Netdata's own chart

![Netdata service CPU](../screenshots/netdata-service-cpu-before-after.png)

The systemd service chart shows the same three levels as the manual measurements: ~12–13% from install until 09:00, a short intermediate step around 9% after the first change, and ~7% after the second. Two independent methods agree.

The chart for the core process alone shows only one step (~4.6% → ~3.3%), because `apps.plugin` is accounted as a separate application group:

![Netdata core process CPU](../screenshots/netdata-core-process-cpu.png)

## What I traded

- Resolution: 1 s → 2 s. Spikes shorter than 2 s are averaged. For a home server this does not matter; for reference, Zabbix templates commonly poll every 60 s.
- Per-application charts refresh every 5 s.
- Gained: twice the history in the same disk space.

What I did **not** trade: anomaly detection. Disabling ML would have saved more CPU, but it was the reason for choosing Netdata in the first place.

**Hypothesis that failed:** I estimated that halving the collection frequency would roughly halve the remaining CPU. It cut 18%. A large part of Netdata's cost does not scale with how often it collects.

## Dashboard cost

With the dashboard open, especially the anomaly analysis view, Netdata's CPU rises visibly (see the end of the chart above, when I was taking these screenshots). The numbers above were all measured with the dashboard closed.

## Anomaly detection

![Anomaly analysis](../screenshots/netdata-anomalies.png)

- Node anomaly rate at rest: 0.2–0.4%, with two short findings peaking at 0.8%.
- After the configuration changes, the per-application, users, groups and uptime sections showed 100% anomaly rates for a while. Expected: the models had learned the pre-change behaviour (1 s collection, `apps.plugin` every 1 s), and process uptime resets on every restart. They are false positives until the models retrain.
- The Anomalies tab failed with "Discovery worker failed" in Safari on macOS and on iPhone (all iOS browsers use WebKit). It works in Chrome. The ML itself was working the whole time, as the per-section anomaly rates showed.

## Small fix found along the way

The agent logged an error every minute: `start watching '/etc/netdata/scripts.d': no such file or directory`. Creating the directory stopped it.
