#!/usr/bin/env bash
# Rank systemd services, LXC containers and VMs by bytes written, projected to GiB/day.
# Usage: cgroup-writes.sh [seconds=300]
set -euo pipefail
shopt -s nullglob

SECS="${1:-300}"
ROOT=/sys/fs/cgroup

snapshot() {
  local f
  for f in "$ROOT"/system.slice/*/io.stat "$ROOT"/lxc/*/io.stat "$ROOT"/qemu.slice/*/io.stat; do
    awk -v name="${f#"$ROOT"/}" '
      { for (i = 1; i <= NF; i++) if ($i ~ /^wbytes=/) { split($i, kv, "="); t += kv[2] } }
      END { sub(/\/io.stat$/, "", name); print name, t + 0 }' "$f"
  done | sort
}

before=$(mktemp); after=$(mktemp)
trap 'rm -f "$before" "$after"' EXIT

snapshot > "$before"; sleep "$SECS"; snapshot > "$after"

join "$before" "$after" | awk -v s="$SECS" '{
  mib = ($3 - $2) / 1048576
  if (mib > 0.05) printf "%-55s %7.1f MiB -> %5.2f GiB/day\n", $1, mib, mib * 86400 / s / 1024
}' | sort -k2 -nr
