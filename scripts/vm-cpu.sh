#!/usr/bin/env bash
# Host CPU used by a Proxmox VM (its QEMU process), as % of one core.
# Usage: vm-cpu.sh <vmid> [seconds=60]
set -euo pipefail

VMID="${1:?usage: vm-cpu.sh <vmid> [seconds]}"
SECS="${2:-60}"
PIDFILE="/run/qemu-server/$VMID.pid"

[[ -r "$PIDFILE" ]] || { echo "VM $VMID is not running on this host" >&2; exit 1; }
PID=$(cat "$PIDFILE")
HZ=$(getconf CLK_TCK)

# Fields 14 and 15 of /proc/<pid>/stat: utime and stime, in clock ticks.
c1=$(awk '{print $14 + $15}' "/proc/$PID/stat"); sleep "$SECS"
c2=$(awk '{print $14 + $15}' "/proc/$PID/stat")
awk -v a="$c1" -v b="$c2" -v hz="$HZ" -v s="$SECS" -v id="$VMID" \
  'BEGIN { printf "VM %s: %.2f%% of one core\n", id, (b - a) / hz / s * 100 }'
