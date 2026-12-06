#!/usr/bin/env bash
# Write rate of a physical block device, projected to GiB/day.
# Usage: disk-writes.sh [device=sda] [seconds=300]
set -euo pipefail

DEV="${1:-sda}"
SECS="${2:-300}"
STAT="/sys/block/$DEV/stat"

[[ -r "$STAT" ]] || { echo "not found: $STAT" >&2; exit 1; }

# Field 7 = sectors written (always 512-byte units in this file).
w1=$(awk '{print $7}' "$STAT"); sleep "$SECS"
w2=$(awk '{print $7}' "$STAT")
awk -v a="$w1" -v b="$w2" -v s="$SECS" -v d="$DEV" 'BEGIN {
  mib = (b - a) * 512 / 1048576
  printf "%s: %.1f MiB in %d s -> %.2f GiB/day\n", d, mib, s, mib * 86400 / s / 1024
}'
