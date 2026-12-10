# 08 — A portable power station as a real UPS

## Why

The whole shelf (satellite internet terminal, router, switch, NAS, Proxmox host) runs from a portable power station that switches to battery in under 10 ms. It kept everything up during outages, but nothing knew an outage was happening: no notification, and no clean shutdown if the battery ran out. A few days earlier an outage had already ended in an unclean stop.

Goal: the host learns about power events over USB, tells me, and shuts everything down in order before the battery is empty, including the NAS.

## Step 1: does Linux see it?

```
$ lsusb | grep -i ecoflow
Bus 001 Device 002: ID 3746:ffff EcoFlow EF-UPS-RIVER 3 Plus
```

It identifies itself as a UPS over USB HID. Network UPS Tools (NUT) handles that class with its generic `usbhid-ups` driver.

## Step 2: the distribution's NUT is too old

Proxmox VE 9 is based on Debian 13, which ships NUT 2.8.1. Testing the driver in debug mode without installing anything permanent:

```
match_function_subdriver (non-SHUT mode): failed to match a subdriver to vendor and/or product ID
No matching HID UPS found
```

EcoFlow support was added to NUT in a later release. Options considered:

| Option | Verdict |
|---|---|
| Install NUT from Debian testing | Rejected: mixes package suites on a hypervisor; risky on the next Proxmox upgrade |
| Wait for a backport | Unknown timeline |
| Compile NUT 2.8.5 from source | Chosen, but **test first, install second** |

I compiled only the `usbhid-ups` driver, with the same paths as the Debian package, and ran it from the build directory before touching the system:

```
Using subdriver: EcoFlow HID 0.01
Path: UPS.PowerSummary.RemainingCapacity, Value: 93
Path: UPS.PowerSummary.PresentStatus.ACPresent, Value: 1
Path: UPS.PowerSummary.RemainingCapacityLimit, Value: 20
```

Charge, AC presence and a low-battery threshold: everything a shutdown policy needs.

## Step 3: installing it without fighting apt

Only the driver is from source. `upsd`, `upsmon` and the systemd units stay on the Debian package, so they keep receiving security updates. To stop `apt` from overwriting the compiled driver on the next upgrade, I used Debian's own mechanism for exactly this:

```bash
dpkg-divert --local --rename --divert /lib/nut/usbhid-ups.debian --add /lib/nut/usbhid-ups
install -m 755 drivers/usbhid-ups /lib/nut/usbhid-ups
```

Two more pieces were needed:

- A udev rule granting the `nut` group access to `3746:ffff`. The packaged rules do not know this device, and the driver drops root privileges.
- `upsmon` configured to shut down only on **low battery while on battery** (`OB` + `LB`), not on the first second of an outage. Proxmox stops guests cleanly before the host goes down.

## Step 4: the NAS joins in

The Synology NAS can act as a NUT client, with one quirk: DSM hard-codes the UPS name (`ups`), user (`monuser`) and password (`secret`) and rewrites its config on boot. So the UPS was renamed on the server side, and `monuser` was added as a **secondary** (read-only) user. It can see the status but cannot trigger a shutdown.

The rename did not break monitoring, because the Netdata alerts match the chart **context** (`upsd.ups_status`), not the chart name.

The NAS waits 5 minutes on battery, then goes to standby (services stopped, volumes unmounted) to leave more battery for the internet connection.

![The NAS reading the power station through the Proxmox host](../screenshots/nas-ups-client.png)

## Step 5: alerts

Two Netdata alerts on `upsd.ups_status`, routed to Telegram like the rest ([case study 07](07-telegram-alerting.md)):

- `homelab_ups_on_battery`: power is out.
- `homelab_ups_low_battery`: the host is about to shut down.

Since the internet equipment is on the same battery, the message can actually be delivered during an outage.

## Results

**Planned test** (unplugging the station from the wall):

| Event | Time |
|---|---|
| CRITICAL on the phone | 12:10:07 |
| Recovery message | 12:10:57 |
| On battery | 50 s |

![Telegram: UPS on battery and recovery](../screenshots/telegram-ups-alert.png)

**Real outage, two days later:**

```
07:45:49  UPS on battery.
07:45:51  upsmon: Wake up from hibernation, ignore UPS deadtime
07:46:13  UPS back online, not in safe mode
```

A 24-second outage. Netdata's alert reached the phone, and the NAS sent its own email. Nothing went down.

## What I got wrong

| I said | Reality |
|---|---|
| The battery reports about 35 minutes of runtime | The raw value was 2107 **minutes**, not seconds; NUT converted it to 126,420 s. And while on mains the figure is meaningless, because the load bypasses the battery. Real runtime can only be measured on battery. |
| My config files were written correctly | A terminal's bracketed-paste marker broke the line that generated the `upsmon` password, so both files got an **empty** password. Caught by checking the files with `grep -c` before starting the services. |

## Not measured

- Actual runtime under the full shelf load. It requires draining the battery to 20%, which means a real shutdown; scheduled for a convenient moment rather than done casually.
- The power-on path after a full shutdown. The BIOS is set to power on when AC returns, but the station never cuts its output if mains comes back first. In that case the host stays off until switched on manually, which I accepted.
