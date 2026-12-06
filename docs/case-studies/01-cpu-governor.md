# 01 — CPU governor

## Hypothesis

Proxmox leaves the CPU on the `performance` governor. At idle, 5 of the 8 threads were reported between 3.4 and 3.6 GHz, close to the i7-6700T's 3.6 GHz turbo. Switching to `powersave` should be the biggest power saving of the whole project.

## First problem: how to measure it

The obvious meter was the portable power station's wall reading: about 80 W, but swinging between 69 and 92 W. That meter also powers the satellite internet terminal, the router, the switch and another computer. A change of a few watts on the CPU would disappear in that noise.

So I measured the CPU package directly with Intel RAPL, a cumulative energy counter exposed by the kernel:

```bash
scripts/rapl-power.sh 60 3
```

## Change

```bash
for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo powersave > "$f"; done
```

With `intel_pstate` and hardware P-states (HWP), `powersave` is not "slow": the energy-performance preference switches automatically to `balance_performance`, and the CPU still boosts immediately under load.

Made persistent with a oneshot unit: [`config/cpu-powersave.service`](../../config/cpu-powersave.service).

## Result

| | `performance` | `powersave` |
|---|---|---|
| RAPL, 3 × 60 s | 1.76 / 1.75 / 1.74 W | 1.24 / 1.24 / 1.25 W |
| Average | 1.75 W | **1.24 W** |
| Idle frequencies | 5 threads at 3.4–3.6 GHz | all threads at 800–900 MHz |

−0.51 W, or −29% of CPU package power. About 4.4 kWh per year.

## Verdict

Kept: it is free, the CPU runs cooler, and the battery lasts slightly longer during an outage.

But the hypothesis was wrong in magnitude. Even on `performance` the package only drew 1.75 W at idle, because the cores spend most of their time asleep in C-states, where frequency barely matters. The reported MHz were misleading: they describe the frequency requested while awake, not how often the core is awake.

**Lesson:** a frequency reading is not a power reading. Measure the quantity you care about.

## Side note: systemd oneshot status

The first version of the unit showed `inactive (dead)` after running successfully, which looks like a failure in `systemctl status`. Adding `RemainAfterExit=yes` makes it report `active` while its effect is in place.
