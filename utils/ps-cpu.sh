#!/bin/bash
set -euo pipefail
#
# ps-cpu — List running processes ordered by CPU usage
#
# Shows each process's recent CPU usage (%), aggregated by process name.
# On multi-core systems values can exceed 100% (each core adds up to 100%).
# Below the table, the busiest single processes are listed with their full
# command, since a name such as "python3" does not say what is running.
#
# INSTALL AS A COMMAND
# --------------------
# Option A – symlink (script stays here, changes are instant):
#   sudo ln -s /home/frznn/dev/frznn/linux-scripts/utils/ps-cpu.sh /usr/local/bin/ps-cpu
#   sudo chmod +x /home/frznn/dev/frznn/linux-scripts/utils/ps-cpu.sh
#
# Then run with: ps-cpu

# Parse process CPU%, aggregate by process name, then print sorted output.
# ps reports pcpu with one decimal below 100 ("1.5") and as a whole number from
# 100 up ("520"). Both must be accepted, or the busiest processes go missing.
# Values are stored as scaled integers (cpu * 10) for bash integer arithmetic.
declare -A CPU_SUM_X10
declare -A PATH_BY_NAME
declare -A CPU_X10_BY_PID

while read -r pid cpu; do
    [[ "$pid" =~ ^[0-9]+$ && "$cpu" =~ ^([0-9]+)(\.([0-9]))?$ ]] || continue

    # "1.5" → 15, "520" → 5200; 10# forces base-10 so a leading 0 is not octal
    cpu_int=$(( 10#${BASH_REMATCH[1]} * 10 + ${BASH_REMATCH[3]:-0} ))
    (( cpu_int > 0 )) || continue

    comm_file="/proc/$pid/comm"
    [[ -r "$comm_file" ]] || continue
    if ! read -r name < "$comm_file"; then
        continue
    fi
    [[ -n "$name" ]] || continue

    path=""
    # Prefer the kernel-reported executable path when available.
    path="$(readlink "/proc/$pid/exe" 2>/dev/null || true)"

    if [[ -z "$path" && -r "/proc/$pid/cmdline" ]]; then
        # /proc/<pid>/cmdline is NUL-separated; first token is argv[0].
        IFS= read -r -d '' path < "/proc/$pid/cmdline" || true
        path="${path%% *}"
    fi
    [[ -n "$path" ]] || path="$name"

    CPU_X10_BY_PID["$pid"]=$cpu_int
    CPU_SUM_X10["$name"]=$(( ${CPU_SUM_X10["$name"]:-0} + cpu_int ))

    current_path="${PATH_BY_NAME["$name"]:-}"
    if [[ -z "$current_path" || "$current_path" == "$name" || ( "$current_path" != /* && "$path" == /* ) ]]; then
        PATH_BY_NAME["$name"]="$path"
    fi
done < <(LC_ALL=C ps -eo pid=,pcpu=)

nproc_count=$(nproc)

{
    for name in "${!CPU_SUM_X10[@]}"; do
        printf "%s\034%s\034%s\n" \
            "${CPU_SUM_X10[$name]}" \
            "$name" \
            "${PATH_BY_NAME[$name]:-$name}"
    done
} | LC_ALL=C sort -t$'\034' -k1,1nr | awk -F'\034' -v nproc="$nproc_count" '
BEGIN {
    sep = "────────────────────────────────────────────────────────────────────────"
    printf "%7s  %5s   %-22s   %s\n", "CORE%", "SYS%", "Process", "Path"
    print sep
}
{
    cpu_x10  = $1 + 0
    name     = $2
    path     = $3
    core_pct = cpu_x10 / 10          # % of one core (can exceed 100% for multi-threaded)
    sys_pct  = core_pct / nproc      # % of total CPU capacity across all cores

    printf "%6.1f%%  %4.1f%%  %-22.22s   %s\n", core_pct, sys_pct, name, path
}
END {
    print sep
}'

# Print the busiest processes one by one, with their full command
BUSIEST_COUNT=5
# Cut each line to the terminal's width; no limit when output is piped.
cols=0
if [[ -t 1 ]]; then
    read -r _ cols < <(stty size 2>/dev/null </dev/tty) || cols=0
fi

printf "\nBusiest processes\n%7s  %8s   %s\n" "CORE%" "PID" "Command"
while read -r cpu_x10 pid; do
    # The process may have ended since it was listed. Arguments are set by the
    # program, so control characters are replaced before they reach the terminal.
    cmd="$( { tr '\0' ' ' < "/proc/$pid/cmdline"; } 2>/dev/null || true)"
    cmd="${cmd//[[:cntrl:]]/ }"
    if [[ -z "$cmd" ]]; then
        { read -r cmd < "/proc/$pid/comm"; } 2>/dev/null || continue
        cmd="[$cmd]"  # kernel threads have no command line
    fi
    printf -v line "%5d.%d%%  %8d   %s" $(( cpu_x10 / 10 )) $(( cpu_x10 % 10 )) "$pid" "$cmd"
    (( cols > 0 )) && line="${line:0:cols}"
    printf "%s\n" "$line"
done < <(
    for pid in "${!CPU_X10_BY_PID[@]}"; do
        printf "%d %d\n" "${CPU_X10_BY_PID[$pid]}" "$pid"
    done | LC_ALL=C sort -k1,1nr | awk -v n="$BUSIEST_COUNT" 'NR <= n'
)

# Print load average as a utilization % of total CPU capacity
read -r avg1 _ < /proc/loadavg
utilized=$(awk "BEGIN { printf \"%.0f\", $avg1 / $nproc_count * 100 }")
printf "\nSystem CPU (%d cores)  |  ~%d%% utilized\n" \
    "$nproc_count" "$utilized"
