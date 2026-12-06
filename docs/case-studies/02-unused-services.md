# 02 — Unused services

## What I found

After upgrading Proxmox VE from 9.2.3 to 9.3.1, the upgrade log showed new packages and units being enabled, among them `multipath-tools` with `multipathd.service`, plus `nvmf-autoconnect` and `nvmefc-boot-connections`.

Multipath is for SAN storage reached through more than one path. This host has a single SATA SSD.

## Checks before touching it

```bash
multipath -ll                     # empty: no multipath devices
lsblk -o NAME,TYPE,SIZE,MOUNTPOINT # no mpath devices under sda
systemctl status multipathd       # 21.6 MB RAM, 188 ms CPU in 29 min
```

## Change

```bash
systemctl disable --now multipathd.service multipathd.socket
```

The socket had to be disabled too, otherwise socket activation could start the daemon again. The package itself was **not** removed: it may be a dependency of Proxmox packages, and removing it could pull other packages with it.

The two NVMe-oF units were left alone. They are `inactive (dead)`: they run for an instant at boot, find nothing and exit.

## Also checked: HA services

`pve-ha-lrm` and `pve-ha-crm` are commonly disabled on single-node homelabs because they write to disk constantly. Here they were already inactive, so nothing to do.

## Verdict

Small gain (21.6 MB RAM, negligible CPU), but the real finding is process: **an upgrade can enable services you never asked for.** Reading the upgrade log is part of the job.
