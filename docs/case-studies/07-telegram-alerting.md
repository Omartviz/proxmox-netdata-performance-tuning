# 07 — Alerting to Telegram: only what matters

## Goal

Netdata ships with hundreds of stock alerts. Sending all of them to a phone would train me to ignore the phone. The goal was a short list of alerts where every message means "act now" or "act soon", and nothing else.

## The list

Decided before writing a single line of configuration, grouped by how fast I need to react.

| Severity | Alert | Condition |
|---|---|---|
| Critical | DNS filter down | AdGuard stops answering a DNS query for a blocked domain (answered locally, so it works without internet) |
| Critical | Password manager down | HTTP check to Vaultwarden fails |
| Critical | VPN subnet router down | Ping to the Tailscale container fails |
| Critical | UPS on battery / low battery | See [case study 08](08-ups-nut-ecoflow.md) |
| High | Thin pool full | Data or metadata above 80% |
| High | Root filesystem full | Above 85% |
| High | SSD health | SMART status failed, reallocated sectors, or life below threshold |
| Medium | CPU too hot | Above 75 °C, sustained |
| Medium | CPU saturated | Above 85% (warning) / 95% (critical) for 15 minutes |
| Medium | Disk saturated | Busy above 90% for 15 minutes |
| Medium | Swapping | Sustained swap activity |
| Medium | Anomalies | Node anomaly rate above 2% for 15 minutes |

16 alerts in total, all in two files: [`homelab.conf`](../../restore-kit/setup-homelab.sh) (14, written by the restore kit) and `homelab-ups.conf` (2).

Deliberately **not** on the list: Netdata's own CPU usage (the dashboard already shows it, and [case study 05](05-netdata-cpu.md) dealt with it) and "internet down" (see below).

## Design: silence by default, opt in by role

Instead of disabling stock alerts one by one, every custom alert uses `to: homelab`, and only that role is routed to Telegram:

```bash
# /etc/netdata/health_alarm_notify.conf
SEND_TELEGRAM="YES"
DEFAULT_RECIPIENT_TELEGRAM="disabled"          # fallback for any role not listed
role_recipients_telegram[sysadmin]="disabled"  # stock alerts
role_recipients_telegram[homelab]="<chat id>"  # mine
```

Stock alerts keep evaluating and stay visible in the dashboard, so nothing is lost. They just never reach the phone.

## Testing with real outages

Each service alert was tested by actually stopping the container, not with Netdata's test message:

| Service stopped | Time to CRITICAL on the phone | Time to recovery message after restart |
|---|---|---|
| Vaultwarden | 94 s | 81 s |
| Tailscale subnet router | 81 s | 27 s |

The delays are the sum of the check interval, the lookup window and the `delay:` hysteresis, which is there on purpose so a single lost ping does not page me.

The design was later confirmed by a real incident: the subnet router container stopped, the alert arrived, and I reached the host through a second, independent tailnet to restart it.

## Mistake 1: a stock alert leaked through

The first time I stopped Vaultwarden, I also got a message from a stock HTTP alert I had never configured. Its role was `webmaster`, which I had not listed, and unlisted roles fell back to the default recipient: my chat.

**Fix:** `DEFAULT_RECIPIENT_TELEGRAM="disabled"`. Now anything not explicitly routed is silent.

**Lesson:** an allow-list is only an allow-list if the default is deny.

## Mistake 2: an alert that silently grew

The Tailscale alert was written as a template on every chart of type `ping.host_packet_loss`. At the time there was only one ping job, so it matched exactly one chart.

Days later I added pings to 1.1.1.1 and 8.8.8.8 to graph internet outages. The template now matched **three** charts. Nothing failed; the restore kit's final check simply reported `18 of 16` alerts. Without that count, the first symptom would have been "Tailscale is down" messages every night at 22:30, when a scheduled job cuts internet access for the household, and two false recoveries every morning.

**Fix:** pin the template to the host label.

```
 template: homelab_tailscale_reachable
       on: ping.host_packet_loss
chart labels: host=${TAILSCALE_IP}
```

**Lesson:** a template without a label filter is a promise about what charts exist today, not tomorrow. Counting the loaded alert instances after every change is what caught it.

## Mistake 3: concluding data was missing

While checking the SMART charts I piped the chart list through `head -30`, saw no SMART charts, and started troubleshooting a collector that was working. The charts were on line 40-something.

**Lesson:** filter with `grep`, never truncate with `head`, when the question is "does X exist".

## An alert I decided not to create

"Internet down" sounded useful until I asked how the message would be delivered: through the internet. A CRITICAL can never arrive; only the recovery message would, after the fact.

Instead, the 1.1.1.1 and 8.8.8.8 pings exist **without** an alert. The dashboard keeps the history, so any outage outside the nightly cut window is visible with its exact start and duration when I need it.

## Verdict

16 alerts, each one tested or reasoned through, and a quiet phone. The two configuration mistakes were both caught by checking the system's actual state (a leaked message, an alert count) instead of trusting the configuration I had written.
