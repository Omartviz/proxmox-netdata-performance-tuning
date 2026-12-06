#!/usr/bin/env bash
# CPU used by a cgroup (a service and all its child processes), as % of one core.
# Usage: cgroup-cpu.sh <cgroup path under /sys/fs/cgroup> [seconds=60]
# Example: cgroup-cpu.sh system.slice/netdata.service
set -euo pipefail

CG="${1:?usage: cgroup-cpu.sh <cgroup path> [seconds]}"
SECS="${2:-60}"
STAT="/sys/fs/cgroup/$CG/cpu.stat"

[[ -r "$STAT" ]] || { echo "not found: $STAT" >&2; exit 1; }

u1=$(awk '/^usage_usec/ {print $2}' "$STAT"); sleep "$SECS"
u2=$(awk '/^usage_usec/ {print $2}' "$STAT")
awk -v a="$u1" -v b="$u2" -v s="$SECS" -v cg="$CG" \
  'BEGIN { printf "%s: %.2f%% of one core\n", cg, (b - a) / s / 1e6 * 100 }'
