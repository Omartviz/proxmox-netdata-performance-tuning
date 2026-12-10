#!/bin/sh
# Lightweight disk wake-up tracer for a NAS (BusyBox/ash compatible).
# Every 10 s it compares the disk's I/O counters; when they change, it logs which
# processes read, wrote or swapped in, and the TCP connections open at that moment.
# It writes ONLY to /tmp (RAM), so it does not wake the disk it is watching.
# Usage (root):  nohup sh nas-io-tracer.sh sdb >/dev/null 2>&1 &     Stop: pkill -f nas-io-tracer
DISK=${1:-sdb}
LOG=/tmp/io-tracer.log
snap() {
  awk 'FILENAME ~ /\/io$/ { split(FILENAME,a,"/"); p=a[3]
         if($1=="read_bytes:") r[p]=$2; if($1=="write_bytes:") w[p]=$2 }
       FILENAME ~ /\/stat$/ { split(FILENAME,a,"/"); p=a[3]; l=$0
         i=index(l,"("); j=index(l,")"); c[p]=substr(l,i+1,j-i-1)
         split(substr(l,j+2),f," "); m[p]=f[10] }
       END { for (p in c) print p, r[p]+0, w[p]+0, m[p]+0, c[p] }' \
       /proc/[0-9]*/io /proc/[0-9]*/stat 2>/dev/null
}
snap > /tmp/io-tracer.old
prev=$(awk -v d="$DISK" '$3==d{print $4, $8}' /proc/diskstats)
echo "=== start $(date '+%F %T')" >> $LOG
while true; do
  sleep 10
  cur=$(awk -v d="$DISK" '$3==d{print $4, $8}' /proc/diskstats)
  snap > /tmp/io-tracer.new
  if [ "$cur" != "$prev" ]; then
    {
    echo "=== $(date '+%F %T') reads/writes completed: $prev -> $cur"
    awk 'NR==FNR{r[$1]=$2;w[$1]=$3;m[$1]=$4;next}
         ($1 in r) && ($2>r[$1] || $3>w[$1] || $4>m[$1]) {
           n=$5; for(k=6;k<=NF;k++) n=n" "$k
           print "   proc", n, "pid", $1, "read", $2-r[$1], "write", $3-w[$1], "swapin", $4-m[$1] }' \
         /tmp/io-tracer.old /tmp/io-tracer.new
    netstat -tn 2>/dev/null | awk '/ESTABLISHED/ && $4 !~ /:22$/ {print "   conn", $5, "->", $4}'
    } >> "$LOG"
  fi
  mv /tmp/io-tracer.new /tmp/io-tracer.old
  prev=$cur
done
