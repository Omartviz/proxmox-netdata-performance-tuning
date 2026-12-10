#!/usr/bin/env bash
# =============================================================================
# setup-homelab.sh
# Restores the Proxmox host tuning, Netdata monitoring, Telegram alerts,
# EcoFlow UPS (NUT) and the weekly backups to the NAS, as of 8 Dec 2026.
#
# - Idempotent: safe to run again; steps already applied are left as they are.
# - Host-level only: guests (LXC/VM) are restored from their own backups.
#
# Usage:
#   ./setup-homelab.sh               apply everything
#   ./setup-homelab.sh --test        apply everything and send a Telegram test
#   ./setup-homelab.sh --check       only show the current state, change nothing
#
# Requires setup-homelab.real.conf next to this script.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF="${CONF:-$SCRIPT_DIR/setup-homelab.real.conf}"

# Paths can be overridden for testing.
ETC="${ETC:-/etc}"
ND_ETC="$ETC/netdata"
ND_STOCK="${ND_STOCK:-/usr/lib/netdata/conf.d}"
ND_PLUGINS="${ND_PLUGINS:-/usr/libexec/netdata/plugins.d}"
BIN="${BIN:-/usr/local/bin}"
NUT_DRV="${NUT_DRV:-/lib/nut}"
SRC="${SRC:-/usr/local/src}"
PVE="${PVE:-$ETC/pve}"
EXPECTED_ALERTS=16   # 14 in homelab.conf + 2 in homelab-ups.conf

MODE="apply"
case "${1:-}" in
  --test)  MODE="test" ;;
  --check) MODE="check" ;;
  "")      ;;
  *) echo "Uso: $0 [--test|--check]"; exit 1 ;;
esac

# ---------- output helpers ----------
step()    { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
ok()      { printf '   \033[32m✔\033[0m %s\n' "$*"; }
changed() { printf '   \033[33m✚\033[0m %s\n' "$*"; }
warn()    { printf '   \033[31m!\033[0m %s\n' "$*"; }

# Write a file only if its content differs. Content comes from stdin.
write_file() {
  local dest="$1" mode="${2:-644}" tmp
  tmp="$(mktemp)"; cat > "$tmp"
  if [[ -f "$dest" ]] && cmp -s "$tmp" "$dest"; then
    ok "$dest sin cambios"; rm -f "$tmp"; return 1
  fi
  mkdir -p "$(dirname "$dest")"
  install -m "$mode" "$tmp" "$dest"; rm -f "$tmp"
  changed "$dest escrito"; return 0
}

# Set KEY="value" in a shell-style config file (replace or append).
# KEY is literal (it may contain [brackets]); it is escaped for regex internally.
set_kv() {
  local file="$1" key="$2" value="$3" re
  re="${key//[/\\[}"; re="${re//]/\\]}"
  if grep -qxF "${key}=\"${value}\"" "$file"; then
    ok "$key ya configurado"
  elif grep -qE "^${re}=" "$file"; then
    sed -i "s|^${re}=.*|${key}=\"${value}\"|" "$file"; changed "$key actualizado"
  else
    printf '%s="%s"\n' "$key" "$value" >> "$file"; changed "$key agregado"
  fi
}

# Append a [section] with its lines to an ini-style file if the section is missing.
ensure_section() {
  local file="$1" section="$2"; shift 2
  if grep -qF "[$section]" "$file" 2>/dev/null; then
    ok "[$section] ya existe en $(basename "$file")"
  else
    { printf '\n[%s]\n' "$section"; printf '    %s\n' "$@"; } >> "$file"
    changed "[$section] agregado a $(basename "$file")"
  fi
}

# ---------- preconditions ----------
[[ $EUID -eq 0 ]] || { echo "Ejecuta como root."; exit 1; }
[[ -f "$CONF" ]] || { echo "No encuentro $CONF (copia setup-homelab.conf.example y llénalo)."; exit 1; }
# shellcheck source=/dev/null
source "$CONF"
: "${TELEGRAM_BOT_TOKEN:?Falta TELEGRAM_BOT_TOKEN en $CONF}"
: "${TELEGRAM_CHAT_ID:?Falta TELEGRAM_CHAT_ID en $CONF}"
: "${ADGUARD_IP:?}" "${DNS_TEST_DOMAIN:?}" "${VAULTWARDEN_URL:?}" "${TAILSCALE_IP:?}" "${DISK_DEVICE:?}"
: "${HOST_IP:?Falta HOST_IP en $CONF}" "${NAS_IP:?Falta NAS_IP en $CONF}" "${NAS_EXPORT:?Falta NAS_EXPORT en $CONF}" "${NUT_VERSION:?Falta NUT_VERSION en $CONF}"

if [[ "$MODE" == "check" ]]; then
  step "Estado actual (no se cambia nada)"
  printf '   Gobernador CPU:     %s\n' "$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo '?')"
  printf '   multipathd:         %s\n' "$(systemctl is-active multipathd 2>/dev/null || true)"
  printf '   swappiness:         %s\n' "$(cat /proc/sys/vm/swappiness)"
  printf '   Netdata:            %s\n' "$(systemctl is-active netdata 2>/dev/null || echo 'no instalado')"
  printf '   journald@netdata:   %s\n' "$(grep -s '^Storage=' "$ETC/systemd/journald@netdata.conf" || echo 'sin configurar')"
  printf '   Alertas homelab:    %s de %s\n' "$(curl -s http://localhost:19999/api/v1/alarms?all 2>/dev/null | jq '[.alarms[] | select(.name|startswith("homelab"))] | length' 2>/dev/null || echo '?')" "$EXPECTED_ALERTS"
  printf '   Driver NUT:         %s\n' "$("$NUT_DRV/usbhid-ups" -V 2>&1 | grep -o 'Tools [0-9.]*' | head -1 || echo 'no instalado')"
  printf '   UPS:                %s\n' "$(upsc ups@localhost ups.status 2>/dev/null || echo 'sin respuesta')"
  printf '   Almacenamiento NAS: %s\n' "$(pvesm status --storage nas-backup 2>/dev/null | awk 'NR==2{print $3}' || true)"
  printf '   Tarea semanal:      %s\n' "$(grep -qs '^vzdump: semanal-nas' "$PVE/jobs.cfg" && echo 'programada' || echo 'no existe')"
  exit 0
fi

# =============================================================================
step "1/11 Paquetes base"
# =============================================================================
missing=()
for p in smartmontools lm-sensors jq fio curl; do
  dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p")
done
if ((${#missing[@]})); then
  apt-get update -qq && apt-get install -y -qq "${missing[@]}" >/dev/null
  changed "instalados: ${missing[*]}"
else
  ok "todos instalados"
fi

# =============================================================================
step "2/11 Gobernador de CPU en powersave (persistente)"
# =============================================================================
if write_file "$ETC/systemd/system/cpu-powersave.service" <<'EOF'
[Unit]
Description=Set CPU governor to powersave

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo powersave > $f; done'

[Install]
WantedBy=multi-user.target
EOF
then systemctl daemon-reload; fi
if systemctl enable --now cpu-powersave.service >/dev/null 2>&1; then
  ok "cpu-powersave activo"
else
  warn "no se pudo activar cpu-powersave.service"
fi

# =============================================================================
step "3/11 Servicios innecesarios"
# =============================================================================
if systemctl list-unit-files multipathd.service >/dev/null 2>&1 \
   && systemctl list-unit-files multipathd.service | grep -q multipathd; then
  if systemctl is-enabled multipathd.service >/dev/null 2>&1 || systemctl is-active multipathd.service >/dev/null 2>&1; then
    systemctl disable --now multipathd.service multipathd.socket >/dev/null 2>&1
    changed "multipathd desactivado"
  else
    ok "multipathd ya desactivado"
  fi
else
  ok "multipathd no instalado"
fi

# =============================================================================
step "4/11 TRIM semanal de contenedores y swappiness"
# =============================================================================
write_file "$ETC/cron.d/pct-fstrim" <<'EOF' || true
# Weekly TRIM of every LXC container volume (Sundays at 04:00, after the 03:00 backups).
# PATH is required: cron.d jobs run with /usr/bin:/bin only, and pct lives in /usr/sbin.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
0 4 * * 0 root for id in $(pct list | awk 'NR>1{print $1}'); do pct fstrim $id; done >/dev/null 2>&1
EOF

if write_file "$ETC/sysctl.d/99-swappiness.conf" <<'EOF'
vm.swappiness=10
EOF
then sysctl --system >/dev/null; fi

# =============================================================================
step "5/11 Netdata"
# =============================================================================
if command -v netdata >/dev/null 2>&1; then
  ok "Netdata ya instalado ($(netdata -v 2>/dev/null | head -1))"
else
  changed "instalando Netdata (canal estable, sin telemetría)..."
  curl -fsSL https://get.netdata.cloud/kickstart.sh -o /tmp/netdata-kickstart.sh
  sh /tmp/netdata-kickstart.sh --stable-channel --disable-telemetry --native-only --non-interactive
fi

mkdir -p "$ND_ETC" "$ND_ETC/scripts.d"   # missing scripts.d made the agent log an error every minute
touch "$ND_ETC/netdata.conf"
ensure_section "$ND_ETC/netdata.conf" "plugin:apps" "update every = 5"
ensure_section "$ND_ETC/netdata.conf" "db" "update every = 2"

# Netdata's own logs in RAM: on disk they caused ~2 GiB/day of writes.
write_file "$ETC/systemd/journald@netdata.conf" <<'EOF' || true
[Journal]
Storage=volatile
RuntimeMaxUse=16M
EOF

# =============================================================================
step "6/11 Recolectores: DNS, HTTP y ping (Tailscale e internet, solo gráfica)"
# =============================================================================
write_file "$ND_ETC/go.d/dns_query.conf" <<EOF || true
jobs:
  - name: adguard
    servers:
      - ${ADGUARD_IP}
    domains:
      - ${DNS_TEST_DOMAIN}
    record_types:
      - A
EOF

write_file "$ND_ETC/go.d/httpcheck.conf" <<EOF || true
jobs:
  - name: vaultwarden
    url: ${VAULTWARDEN_URL}
EOF

write_file "$ND_ETC/go.d/ping.conf" <<EOF || true
jobs:
  - name: tailscale
    hosts:
      - ${TAILSCALE_IP}
  - name: internet
    update_every: 10
    hosts:
      - 1.1.1.1
      - 8.8.8.8
EOF

# =============================================================================
step "7/11 Alertas homelab (14 + 2 de UPS en el paso 9)"
# =============================================================================
write_file "$ND_ETC/health.d/homelab.conf" <<EOF || true
# Homelab alerts: the only ones that notify Telegram (role "homelab").
# Factory alerts keep running; their roles are disabled for Telegram.

# ---------- CRITICAL ----------
 template: homelab_dns_adguard
       on: dns_query.query_status
   lookup: average -2m unaligned of success
    every: 30s
     crit: \$this != nan && \$this < 0.5
    delay: down 2m
  summary: AdGuard DNS is not answering
     info: Most DNS queries to AdGuard failed in the last 2 minutes. Every device at home loses name resolution.
       to: homelab

 template: homelab_vaultwarden_up
       on: httpcheck.status
   lookup: average -2m unaligned percentage of success
    every: 30s
    units: %
     crit: \$this != nan && \$this < 50
    delay: down 2m
  summary: Vaultwarden is not responding
     info: Less than half of the HTTP checks to Vaultwarden succeeded in the last 2 minutes.
       to: homelab

 template: homelab_tailscale_reachable
       on: ping.host_packet_loss
chart labels: host=${TAILSCALE_IP}
   lookup: average -1m unaligned of loss
    every: 30s
    units: %
     crit: \$this != nan && \$this > 80
    delay: down 2m
  summary: Tailscale router container unreachable
     info: The Tailscale subnet router container stopped answering ping. Remote access to the home network is down.
       to: homelab

# ---------- HIGH ----------
 template: homelab_thinpool_data
       on: lvm.lv_data_space_utilization
     calc: \$utilization
    every: 1m
    units: %
     warn: \$this > 80
     crit: \$this > 90
    delay: down 5m multiplier 1.5 max 1h
  summary: Thin pool data above 80%
     info: The LVM thin pool that holds the guest disks is filling up. If it fills, guests can be corrupted.
       to: homelab

 template: homelab_thinpool_metadata
       on: lvm.lv_metadata_space_utilization
     calc: \$utilization
    every: 1m
    units: %
     warn: \$this > 80
     crit: \$this > 90
    delay: down 5m multiplier 1.5 max 1h
  summary: Thin pool metadata above 80%
     info: The LVM thin pool metadata is filling up. Running out of metadata can corrupt the pool.
       to: homelab

 template: homelab_root_space
       on: disk.space
chart labels: mount_point=/
     calc: \$used * 100 / (\$avail + \$used)
    every: 1m
    units: %
     warn: \$this > 85
     crit: \$this > 95
    delay: down 15m multiplier 1.5 max 1h
  summary: Proxmox root filesystem above 85%
     info: The host root filesystem is running out of space.
       to: homelab

 template: homelab_ssd_smart_status
       on: smartctl.device_smart_status
chart labels: device_name=${DISK_DEVICE}
     calc: \$failed
    every: 1m
     crit: \$this != nan && \$this == 1
  summary: SSD SMART self-assessment FAILED
     info: The drive itself reports it is failing. Back up and replace it.
       to: homelab

 template: homelab_ssd_reallocated
       on: smartctl.device_smart_attr_reallocated_sector_ct
chart labels: device_name=${DISK_DEVICE}
     calc: \$reallocated_sector_ct
    every: 5m
    units: sectors
     warn: \$this != nan && \$this > 0
  summary: SSD started reallocating sectors
     info: The drive replaced damaged blocks. Usually the first sign of wear or failure.
       to: homelab

 template: homelab_ssd_life
       on: smartctl.device_smart_attr_remaining_lifetime_perc
chart labels: device_name=${DISK_DEVICE}
     calc: \$remaining_lifetime_perc
    every: 5m
    units: %
     warn: \$this != nan && \$this < 20
     crit: \$this != nan && \$this < 10
  summary: SSD remaining life below 20%
     info: Rated endurance is nearly used up. Plan a replacement.
       to: homelab

# ---------- MEDIUM ----------
 template: homelab_cpu_temperature
       on: system.hw.sensor.temperature.input
chart labels: label=Package*
   lookup: average -5m unaligned of input
    every: 1m
    units: Celsius
     warn: \$this > 75
     crit: \$this > 85
    delay: down 10m
  summary: CPU package above 75 C for 5 minutes
     info: Normal idle is 32-38 C. Sustained high temperature suggests a fan or airflow problem in the enclosure.
       to: homelab

 template: homelab_cpu_usage
       on: system.cpu
   lookup: average -15m unaligned of user,system,softirq,irq,guest
    every: 1m
    units: %
     warn: \$this > 85
     crit: \$this > 95
    delay: down 15m
  summary: CPU above 85% for 15 minutes
     info: Normal is 2-3%. Something is using the CPU continuously, like a stuck process or a looping container.
       to: homelab

 template: homelab_disk_busy
       on: disk.util
chart labels: device=${DISK_DEVICE}
   lookup: average -15m unaligned of utilization
    every: 1m
    units: %
     warn: \$this > 90
    delay: down 15m
  summary: SSD busy above 90% for 15 minutes
     info: The disk has been saturated for a long time. Everything waiting on disk slows down.
       to: homelab

 template: homelab_swap_sustained
       on: mem.swap
   lookup: average -30m unaligned of used
    every: 1m
    units: MiB
     warn: \$this > 256
    delay: down 15m
  summary: Swap in use for 30 minutes
     info: With swappiness at 10, sustained swap use means the host is really short of RAM.
       to: homelab

 template: homelab_anomaly_rate
       on: anomaly_detection.anomaly_rate
   lookup: average -15m unaligned of anomaly_rate
    every: 1m
    units: %
     warn: \$this > 2
    delay: down 15m
  summary: Node anomaly rate above 2% for 15 minutes
     info: Normal is 0.2-0.4%. Something on the host is behaving unusually, even if no threshold alert fired.
       to: homelab
EOF

# =============================================================================
step "8/11 Notificaciones por Telegram (solo rol homelab)"
# =============================================================================
NOTIFY="$ND_ETC/health_alarm_notify.conf"
if [[ ! -f "$NOTIFY" ]]; then
  cp "$ND_STOCK/health_alarm_notify.conf" "$NOTIFY"; changed "copiado health_alarm_notify.conf de fábrica"
fi
set_kv "$NOTIFY" SEND_TELEGRAM "YES"
set_kv "$NOTIFY" TELEGRAM_BOT_TOKEN "$TELEGRAM_BOT_TOKEN"
set_kv "$NOTIFY" DEFAULT_RECIPIENT_TELEGRAM "disabled"   # factory roles fall back to this
set_kv "$NOTIFY" SEND_EMAIL "NO"                          # local mail to root nobody reads
set_kv "$NOTIFY" "role_recipients_telegram[sysadmin]" "disabled"
set_kv "$NOTIFY" "role_recipients_telegram[homelab]" "$TELEGRAM_CHAT_ID"
chown root:netdata "$NOTIFY" 2>/dev/null || true
chmod 640 "$NOTIFY"

# =============================================================================
step "9/11 UPS EcoFlow con NUT (alerta y apagado ordenado)"
# =============================================================================
missing=()
for p in nut-server nut-client; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
if ((${#missing[@]})); then
  apt-get update -qq && apt-get install -y -qq "${missing[@]}" >/dev/null
  changed "instalados: ${missing[*]}"
else
  ok "nut-server y nut-client instalados"
fi

# Debian 13 ships NUT 2.8.1, which does not recognise the EcoFlow (3746:ffff).
# Only the usbhid-ups driver is compiled from source; dpkg-divert keeps apt from overwriting it.
if "$NUT_DRV/usbhid-ups" -V 2>&1 | grep -q "$NUT_VERSION"; then
  ok "driver usbhid-ups $NUT_VERSION ya instalado"
else
  changed "compilando el driver de NUT $NUT_VERSION (tarda 3-5 min)..."
  apt-get install -y -qq build-essential pkg-config libusb-1.0-0-dev >/dev/null
  mkdir -p "$SRC"
  if ! ( cd "$SRC" \
         && { [[ -f "nut-$NUT_VERSION.tar.gz" ]] || curl -fsSLO "https://networkupstools.org/source/${NUT_VERSION%.*}/nut-$NUT_VERSION.tar.gz"; } \
         && rm -rf "nut-$NUT_VERSION" && tar xzf "nut-$NUT_VERSION.tar.gz" && cd "nut-$NUT_VERSION" \
         && ./configure --prefix=/usr --sysconfdir=/etc/nut \
              --with-drvpath=/lib/nut --with-statepath=/run/nut --with-altpidpath=/run/nut \
              --with-user=nut --with-group=nut \
              --with-usb --with-drivers=usbhid-ups --with-docs=no >/tmp/nut-configure.log 2>&1 \
         && make -j"$(nproc)" >/tmp/nut-make.log 2>&1 ); then
    warn "falló la compilación de NUT: revisa /tmp/nut-configure.log y /tmp/nut-make.log"; exit 1
  fi
  dpkg-divert --list "$NUT_DRV/usbhid-ups" | grep -q . \
    || dpkg-divert --local --rename --divert "$NUT_DRV/usbhid-ups.debian" --add "$NUT_DRV/usbhid-ups" >/dev/null
  install -m 755 "$SRC/nut-$NUT_VERSION/drivers/usbhid-ups" "$NUT_DRV/usbhid-ups"
  if "$NUT_DRV/usbhid-ups" -V 2>&1 | grep -q "$NUT_VERSION"; then ok "driver $NUT_VERSION instalado"
  else warn "el driver no reporta $NUT_VERSION"; fi
fi

# Without this rule the nut user cannot open the USB device.
if write_file "$ETC/udev/rules.d/62-nut-ecoflow.rules" <<'EOF'
SUBSYSTEM=="usb", ATTR{idVendor}=="3746", ATTR{idProduct}=="ffff", MODE="0664", GROUP="nut"
EOF
then udevadm control --reload-rules && udevadm trigger --subsystem-match=usb --attr-match=idVendor=3746; fi

# Keep the existing upsmon password so re-runs change nothing; generate one on a fresh install.
UPSMON_PASS=$(awk '/^\[upsmon\]/{f=1;next} /^\[/{f=0} f && $1=="password"{print $3; exit}' "$ETC/nut/upsd.users" 2>/dev/null || true)
[[ -n "$UPSMON_PASS" ]] || UPSMON_PASS=$(openssl rand -hex 16)

nut_changed=0
write_file "$ETC/nut/nut.conf" 640 <<'EOF' && nut_changed=1 || true
MODE=standalone
EOF

# The UPS must be called "ups": the Synology NAS client has that name hard-coded.
write_file "$ETC/nut/ups.conf" 640 <<'EOF' && nut_changed=1 || true
[ups]
  driver = usbhid-ups
  port = auto
  vendorid = 3746
  productid = ffff
  desc = "EcoFlow RIVER 3 Plus"
EOF

write_file "$ETC/nut/upsd.conf" 640 <<EOF && nut_changed=1 || true
LISTEN 127.0.0.1 3493
LISTEN ${HOST_IP} 3493
EOF

# monuser/secret is also hard-coded in Synology DSM; it is a read-only secondary.
write_file "$ETC/nut/upsd.users" 640 <<EOF && nut_changed=1 || true
[upsmon]
  password = ${UPSMON_PASS}
  upsmon primary

[monuser]
  password = secret
  upsmon secondary
EOF

# Shut down only on low battery (status OB + LB). Proxmox stops guests first.
write_file "$ETC/nut/upsmon.conf" 640 <<EOF && nut_changed=1 || true
MONITOR ups@localhost 1 upsmon ${UPSMON_PASS} primary
MINSUPPLIES 1
SHUTDOWNCMD "/sbin/shutdown -h +0"
FINALDELAY 5
EOF
chown root:nut "$ETC"/nut/{nut.conf,ups.conf,upsd.conf,upsd.users,upsmon.conf} 2>/dev/null || true

if ((nut_changed)); then
  systemctl restart nut-driver-enumerator.service >/dev/null 2>&1 || true
  if systemctl restart nut-driver@ups nut-server nut-monitor >/dev/null 2>&1; then
    changed "NUT reiniciado"
  else
    warn "NUT no arrancó: ¿está conectado el USB de la EcoFlow?"
  fi
fi

write_file "$ND_ETC/health.d/homelab-ups.conf" <<'EOF' || true
 template: homelab_ups_on_battery
       on: upsd.ups_status
   lookup: max -10s unaligned of on_battery
    units: status
    every: 10s
     crit: $this == 1
     info: EcoFlow en bateria: se fue la luz en casa
       to: homelab

 template: homelab_ups_low_battery
       on: upsd.ups_status
   lookup: max -10s unaligned of low_battery
    units: status
    every: 10s
     crit: $this == 1
     info: EcoFlow con bateria baja: el Proxmox se apagara en orden
       to: homelab
EOF

# =============================================================================
step "10/11 Respaldos semanales al NAS y avisos por Telegram"
# =============================================================================
if grep -q "^nfs: nas-backup" "$PVE/storage.cfg" 2>/dev/null; then
  ok "almacenamiento nas-backup ya existe"
else
  if pvesm add nfs nas-backup --server "$NAS_IP" --export "$NAS_EXPORT" --content backup --prune-backups keep-last=4; then
    changed "almacenamiento nas-backup agregado"
  else
    warn "no se pudo agregar nas-backup: ¿NAS encendido, NFS activo y permiso para $HOST_IP?"
  fi
fi

# Every guest (current and future), Sundays 03:00, last 4 kept.
if grep -q "^vzdump: semanal-nas" "$PVE/jobs.cfg" 2>/dev/null; then
  ok "tarea de respaldo semanal-nas ya existe"
else
  if pvesh create /cluster/backup --id semanal-nas --schedule "sun 03:00" --storage nas-backup \
      --all 1 --mode snapshot --compress zstd --enabled 1 --notes-template "{{guestname}}" >/dev/null; then
    changed "tarea semanal-nas creada (domingo 03:00)"
  else
    warn "no se pudo crear la tarea semanal-nas"
  fi
fi

# Sends a Telegram message reusing the bot and chat configured for Netdata.
write_file "$BIN/avisar-telegram.sh" 755 <<'EOF' || true
#!/bin/bash
# Uso: avisar-telegram.sh "mensaje"
CONF=/etc/netdata/health_alarm_notify.conf
TOKEN=$(grep -oP '^TELEGRAM_BOT_TOKEN="\K[^"]+' "$CONF")
CHAT=$(grep -oP '^role_recipients_telegram\[homelab\]="\K[^"]+' "$CONF")
curl -s -m 20 "https://api.telegram.org/bot${TOKEN}/sendMessage" \
  --data-urlencode "chat_id=${CHAT}" --data-urlencode "text=$1" >/dev/null
EOF

# vzdump calls this on every phase; only failures notify.
write_file "$BIN/vzdump-hook.sh" 755 <<'EOF' || true
#!/bin/bash
# Proxmox llama este script en cada fase del respaldo; solo avisamos si algo falla
case "$1" in
  backup-abort) /usr/local/bin/avisar-telegram.sh "🔴 Respaldo FALLIDO en HOMELAB: ID $3 ($(date '+%F %H:%M')). Revisa Proxmox → Tasks." ;;
  job-abort)    /usr/local/bin/avisar-telegram.sh "🔴 La tarea de respaldos de HOMELAB se abortó ($(date '+%F %H:%M'))." ;;
esac
exit 0
EOF

touch "$ETC/vzdump.conf"
if grep -q "^script:" "$ETC/vzdump.conf"; then
  ok "gancho de avisos ya configurado en vzdump.conf"
else
  echo "script: /usr/local/bin/vzdump-hook.sh" >> "$ETC/vzdump.conf"; changed "gancho de avisos agregado a vzdump.conf"
fi

# vzdump only covers guests: this keeps the host config (/etc/pve, scripts, keys) on the NAS too.
write_file "$BIN/respaldo-host.sh" 755 <<'EOF' || true
#!/bin/bash
# Respaldo semanal de la configuracion del host Proxmox al NAS
DEST=/mnt/pve/nas-backup/host
KEEP=4
falla() { echo "$(date '+%F %T') ERROR: $1"; /usr/local/bin/avisar-telegram.sh "🔴 Respaldo de configuración del host FALLIDO: $1"; exit 1; }
pvesm status --storage nas-backup >/dev/null 2>&1
mountpoint -q /mnt/pve/nas-backup || falla "NAS no montado"
mkdir -p "$DEST" || falla "no se pudo crear $DEST"
F="$DEST/host-$(hostname)-$(date +%Y_%m_%d-%H_%M).tar.gz"
tar -czf "$F" --ignore-failed-read \
  /etc/pve /etc/network/interfaces /etc/hosts /etc/hostname /etc/resolv.conf \
  /etc/systemd/system/cpu-powersave.service /etc/cron.d /etc/sysctl.d \
  /etc/netdata /etc/systemd/journald@netdata.conf \
  /etc/nut /etc/udev/rules.d/62-nut-ecoflow.rules /etc/vzdump.conf \
  /usr/local/bin /opt/cosas_omar /root /var/spool/cron/crontabs /etc/apt/sources.list.d \
  2>/dev/null
rc=$?
[ $rc -gt 1 ] && { rm -f "$F"; falla "tar terminó con código $rc"; }
ls -1t "$DEST"/host-*.tar.gz | tail -n +$((KEEP+1)) | xargs -r rm -f
echo "$(date '+%F %T') OK $(basename "$F") $(du -h "$F" | cut -f1)"
EOF

write_file "$ETC/cron.d/respaldo-host" <<'EOF' || true
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
30 3 * * 0 root /usr/local/bin/respaldo-host.sh >> /var/log/respaldo-host.log 2>&1
EOF

# =============================================================================
step "11/11 Aplicar y verificar"
# =============================================================================
systemctl daemon-reload
systemctl restart systemd-journald@netdata.service 2>/dev/null || true
systemctl restart netdata
echo "   esperando 60 s a que Netdata arranque y evalúe las alertas..."
sleep 60
netdatacli reload-health >/dev/null 2>&1 || true
sleep 15

count=$(curl -s http://localhost:19999/api/v1/alarms?all \
  | jq '[.alarms[] | select(.name|startswith("homelab"))] | length')
if [[ "$count" == "$EXPECTED_ALERTS" ]]; then ok "$EXPECTED_ALERTS alertas homelab cargadas"
else warn "alertas homelab: $count de $EXPECTED_ALERTS (SMART y UPS pueden tardar unos minutos)"; fi

curl -s http://localhost:19999/api/v1/alarms?all \
  | jq -r '.alarms[] | select(.name|startswith("homelab")) | "      \(.status)\t\(.name)"' | sort -k2

printf '   gobernador: %s | swappiness: %s | multipathd: %s\n' \
  "$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null)" \
  "$(cat /proc/sys/vm/swappiness)" \
  "$(systemctl is-active multipathd 2>/dev/null || true)"
printf '   UPS: %s | NAS: %s | tarea semanal: %s\n' \
  "$(upsc ups@localhost ups.status 2>/dev/null || echo 'sin respuesta')" \
  "$(pvesm status --storage nas-backup 2>/dev/null | awk 'NR==2{print $3}' || true)" \
  "$(grep -qs '^vzdump: semanal-nas' "$PVE/jobs.cfg" && echo 'programada' || echo 'no existe')"

if [[ "$MODE" == "test" ]]; then
  step "Prueba de Telegram (deben llegar 4 mensajes)"
  if runuser -u netdata -- "$ND_PLUGINS/alarm-notify.sh" test homelab >/dev/null 2>&1; then
    ok "Netdata: 3 mensajes enviados"
  else
    warn "Netdata: falló el envío, revisa token y chat ID"
  fi
  if "$BIN/avisar-telegram.sh" "✅ setup-homelab: prueba de avisos de respaldos"; then
    ok "avisos de respaldos: 1 mensaje enviado"
  else
    warn "avisos de respaldos: falló el envío"
  fi
fi

printf '\n\033[1;32mListo.\033[0m\n'
