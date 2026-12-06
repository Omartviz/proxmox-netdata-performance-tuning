# 04 — Lab VM diet

## Context

Once Netdata was running, the "Containers & VMs" view showed the Linux lab VM as the largest consumer on the host, well above all six containers combined. The VM had been installed with a desktop environment, but I had since switched to using it only over SSH.

![Containers and VMs in Netdata](../screenshots/netdata-containers-vms.png)

## Hypothesis

The desktop (display manager, graphical session) and the emulated USB tablet are what keeps the VM busy. Removing them should cut its host CPU noticeably.

## Inside the VM

The guest itself was nearly idle: load 0.00, 372 MB used. Services that had no purpose in a headless VM:

| Service | Action |
|---|---|
| Display manager and graphical target | `systemctl set-default multi-user.target` |
| `ModemManager`, `wpa_supplicant` | disabled (no modem, no Wi-Fi) |
| `avahi-daemon` | left running: it is pulled in by `cups-browsed` |
| CUPS | kept on purpose: printing is part of the certification syllabus the lab is built for |
| Lab services, SSH, `qemu-guest-agent`, NetworkManager | kept |

## On the host

```bash
qm set 106 --tablet 0                 # no graphical console needed any more
qm set 106 --ide2 none,media=cdrom    # detach the leftover installer ISO
```

## Measuring the VM from the host

The guest's own `top` does not show what the VM costs the host. I read the QEMU process counters on the host instead (`scripts/vm-cpu.sh`).

| | Before | After | 7 h later |
|---|---|---|---|
| QEMU process CPU (host view) | 3.52% of a core | 3.33% | 3.37% |
| RAM used inside the guest | 372 MB | **274 MB** | |

## Verdict

The CPU hypothesis was wrong. 3.52% → 3.33% is within the noise of a 60-second sample. That ~3.4% is the fixed cost of keeping any VM running: the guest kernel's timers waking up and QEMU emulating its devices.

In context, 3.4% of one core is about 0.4% of the 8-thread CPU. I considered shutting the VM down when not studying and decided against it: the saving does not justify the friction.

The changes were kept anyway for the RAM (−98 MB in the guest) and because a VM that only runs what it needs is easier to reason about.

**Lesson:** look at a guest from the host's side before optimizing inside it.

## Note on snapshots

The VM has a clean snapshot used to reset the lab. Changes made inside the VM are lost if that snapshot is restored, so a new clean snapshot is taken after the changes instead of overwriting the old one.
