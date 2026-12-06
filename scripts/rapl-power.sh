#!/usr/bin/env bash
# Average CPU package power from Intel RAPL.
# Usage: rapl-power.sh [seconds_per_sample=60] [samples=3]
set -euo pipefail

SECONDS_PER_SAMPLE="${1:-60}"
SAMPLES="${2:-3}"
RAPL=/sys/class/powercap/intel-rapl:0/energy_uj
MAX=/sys/class/powercap/intel-rapl:0/max_energy_range_uj

[[ -r "$RAPL" ]] || { echo "RAPL not available at $RAPL (Intel CPU and root required)" >&2; exit 1; }

for ((i = 1; i <= SAMPLES; i++)); do
  e1=$(cat "$RAPL"); sleep "$SECONDS_PER_SAMPLE"; e2=$(cat "$RAPL")
  # The counter wraps around at max_energy_range_uj.
  if (( e2 < e1 )); then e2=$(( e2 + $(cat "$MAX") )); fi
  awk -v a="$e1" -v b="$e2" -v s="$SECONDS_PER_SAMPLE" -v n="$i" \
    'BEGIN { printf "sample %d: %.2f W\n", n, (b - a) / s / 1e6 }'
done
