# Synology DSM boot task (Control Panel -> Task Scheduler -> Triggered Task, Boot-up, root)
# 1. Compressed swap in RAM (zram) with priority over the disk swap.
# 2. Stop packages DSM does not allow uninstalling.
# 3. Move whatever boot left in the disk swap back to RAM, only if there is room.
if [ ! -e /dev/zram0 ]; then
  insmod /lib/modules/zram.ko num_devices=1
  echo lz4 > /sys/block/zram0/comp_algorithm 2>/dev/null || echo lzo > /sys/block/zram0/comp_algorithm
  echo 320M > /sys/block/zram0/disksize
  mkswap /dev/zram0 && swapon -p 100 /dev/zram0
fi
sleep 120
for p in SupportService SynoFinder StorageAnalyzer ScsiTarget; do
  synopkg stop "$p"
done
# Pages left in the disk swap during boot wake the disk when read back
sleep 60
USED=$(awk '$1=="/dev/md1"{print $4}' /proc/swaps)
AVAIL=$(awk '/MemAvailable/{print $2}' /proc/meminfo)
if [ "${USED:-0}" -gt 0 ] && [ "$AVAIL" -gt $((USED + 102400)) ]; then
  swapoff /dev/md1 && swapon /dev/md1
fi
