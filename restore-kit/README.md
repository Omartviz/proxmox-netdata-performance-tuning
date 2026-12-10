# Restore kit

One script that rebuilds the Proxmox host to the state documented in this repository: tuning, Netdata, the 16 alerts, the UPS and the weekly backups. Background and test results: [case study 10](../docs/case-studies/10-backups-and-restore-kit.md).

The script's console messages are in Spanish, the language of the household that runs it.

## Files

| File | Purpose |
|---|---|
| `setup-homelab.sh` | The script |
| `setup-homelab.conf.example` | Shape of the config file. Copy it to `setup-homelab.real.conf` and fill in real values; never commit that file |

## What it does

| Step | |
|---|---|
| 1 | Base packages (`smartmontools`, `lm-sensors`, `jq`, `fio`, `curl`) |
| 2 | CPU governor `powersave`, persistent ([01](../docs/case-studies/01-cpu-governor.md)) |
| 3 | `multipathd` disabled if present ([02](../docs/case-studies/02-unused-services.md)) |
| 4 | Weekly container TRIM and `vm.swappiness=10` ([03](../docs/case-studies/03-trim-swappiness-cron.md)) |
| 5 | Netdata, with the CPU and disk-write tuning ([05](../docs/case-studies/05-netdata-cpu.md), [06](../docs/case-studies/06-netdata-disk-writes.md)) |
| 6 | Collectors: DNS, HTTP, ping to the VPN router and to the internet (graph only) |
| 7 | 14 alerts in `homelab.conf` ([07](../docs/case-studies/07-telegram-alerting.md)) |
| 8 | Telegram routing: only the `homelab` role notifies |
| 9 | UPS: NUT driver 2.8.5 built from source, `dpkg-divert`, udev rule, NAS client user, 2 alerts ([08](../docs/case-studies/08-ups-nut-ecoflow.md)) |
| 10 | Backups: NFS storage, weekly job, failure notifications, host configuration archive ([10](../docs/case-studies/10-backups-and-restore-kit.md)) |
| 11 | Restart Netdata and verify alerts, UPS, storage and backup job |

## Usage

```bash
cp setup-homelab.conf.example setup-homelab.real.conf
nano setup-homelab.real.conf            # real token, chat ID and IPs
chmod 600 setup-homelab.real.conf

./setup-homelab.sh --check              # report current state, change nothing
./setup-homelab.sh                      # apply
./setup-homelab.sh --test               # apply and send 4 test messages to Telegram
```

Every step prints ✔ if it was already in place or ✚ if it changed something. On a server that is already configured, every line should be ✔.

## Not covered

- Guest contents: restore them from the backup storage.
- Proxmox installation and upgrades.
- The NAS side (NFS share, UPS client, its own boot task: [`config/nas/`](../config/nas/)).
