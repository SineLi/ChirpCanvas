#!/bin/sh
# Read-only sampling. Send stdout to the host to avoid adding to NAND logs.
set -eu
samples=${1:-120}
case "$samples" in ''|*[!0-9]*) echo 'Expected a sample count in seconds' >&2; exit 2;; esac
[ "$samples" -gt 0 ] || exit 2

printf '== identity ==\n'
uname -r
cat /proc/sys/kernel/random/boot_id /proc/cmdline
printf '== modules and processes (start) ==\n'
cat /proc/modules
ps
printf '== memory samples ==\n'
printf 'uptime_s,available_kib,free_kib,slab_kib,sunreclaim_kib,kstack_kib,cma_total_kib,cma_allocated_kib,cma_released_kib,cma_free_kib\n'
i=0
while [ "$i" -lt "$samples" ]; do
    awk '
        FNR == 1 && FILENAME == "/proc/uptime" { uptime = $1 }
        FILENAME == "/proc/meminfo" { stat[$1] = $2 }
        END {
            printf "%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n", uptime,
                stat["MemAvailable:"], stat["MemFree:"], stat["Slab:"], stat["SUnreclaim:"],
                stat["KernelStack:"], stat["CmaTotal:"], stat["CmaAllocated:"], stat["CmaReleased:"], stat["CmaFree:"]
        }' /proc/uptime /proc/meminfo
    i=$((i + 1))
    if [ "$i" -lt "$samples" ]; then sleep 1; fi
done
printf '== system memory and processes (end) ==\n'
cat /proc/meminfo
ps
printf '== relevant kernel messages ==\n'
dmesg | grep -Ei 'out of memory|oom[-_ ]kill|killed process|cma|rknpu|UBIFS (error|warning)|I/O error|watchdog.*(lockup|reboot)' || true
