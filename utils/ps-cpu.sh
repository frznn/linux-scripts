#!/bin/bash
set -euo pipefail
#
# ps-cpu — Show what is loading the CPU now
#
# Measures the CPU for a few seconds, then prints:
#   - the CPU's temperature, whether it is throttling, and how many processes
#     are being started, as far as the machine reports them;
#   - the CPU time by process subtree: the lowest process in each tree that
#     accounts for a real share of the load, counting the work of its short-lived
#     children, which end before any list can show them;
#   - the usage of each running process, aggregated by process name, and what no
#     running process accounts for;
#   - the busiest single processes with their full command, since a name such as
#     "python3" does not say what is running.
# On multi-core systems values can exceed 100% (each core adds up to 100%).
#
# With --average it answers at once instead, from each process's average since
# it started, and prints the last two only.
#
# With --culprits it prints only who is behind the load, for another program to
# read. Its fields are an interface: programs outside this repository parse them.
#
# LIMITS
# ------
# The work of a process that detached from its parent cannot be traced back to
# that parent, and the kernel drops the times of children whose parent ignores
# their exit (SIGCHLD). Both appear only under "everything else".
#
# INSTALL AS A COMMAND
# --------------------
# Option A – symlink (script stays here, changes are instant):
#   sudo ln -s /home/frznn/dev/frznn/linux-scripts/utils/ps-cpu.sh /usr/local/bin/ps-cpu
#   sudo chmod +x /home/frznn/dev/frznn/linux-scripts/utils/ps-cpu.sh
#
# Then run with: ps-cpu

SAMPLE_SECONDS=3

usage() {
    cat <<EOF
Usage: ps-cpu [--average | --culprits]

Show what is loading the CPU now, measured over $SAMPLE_SECONDS seconds.

  --average    show each process's average since it started, without measuring
  --culprits   print only who is behind the load, for programs: a line each, the
               largest first, with the load in % of one core, the PID, the
               directory (empty if unknown) and the command, separated by tabs
  -h, --help   show this help
EOF
}

average=false
culprits=false
for arg in "$@"; do
    case "$arg" in
        --average) average=true ;;
        --culprits) culprits=true ;;
        -h|--help) usage; exit 0 ;;
        *) printf "ps-cpu: unknown option: %s\n" "$arg" >&2; usage >&2; exit 2 ;;
    esac
done
if $average && $culprits; then
    printf "ps-cpu: --average and --culprits cannot be combined\n" >&2
    exit 2
fi

nproc_count=$(nproc)
# Cut long lines to the terminal's width; no limit when output is piped.
cols=0
if [[ -t 1 ]]; then
    read -r _ cols < <(stty size 2>/dev/null </dev/tty) || cols=0
fi

# Print one line, cut to the terminal's width
print_cut() {
    local line="$1"
    (( cols > 0 )) && line="${line:0:cols}"
    printf "%s\n" "$line"
}

# Replace the control characters in the named variable. Programs choose their
# names, arguments and directories, and the terminal would act on such characters.
# Done by bytes, so that a broken encoding hides none: the second pattern is
# U+0080 to U+009F in UTF-8, among them a one-character form of "ESC [".
strip_controls() {
    local LC_ALL=C
    local -n text="$1"
    text="${text//[[:cntrl:]]/ }"
    text="${text//$'\xc2'[$'\x80'-$'\x9f']/ }"
}

# Set $cmd to a process's full command; fail if the process has ended.
read_command() {
    local pid="$1"
    cmd="$( { tr '\0' ' ' < "/proc/$pid/cmdline"; } 2>/dev/null || true)"
    if [[ -z "$cmd" ]]; then
        { read -r cmd < "/proc/$pid/comm"; } 2>/dev/null || return 1
        cmd="[$cmd]"  # kernel threads have no command line
    fi
    strip_controls cmd
}

# ── Sampling ─────────────────────────────────────────────────────────────────

# Print the machine's counters, then one line per process, each line opened by
# the sample's tag:
#   <tag> cpu <uptime s> <busy ticks> <processes started since boot>
#   <tag> proc <pid> <parent> <start time> <own ticks> <own + reaped children's ticks> <reaper>
# <reaper> is 1 for the init and session managers, which adopt every process
# that loses its parent and so take on work that is not theirs. They are told by
# their place and executable, since any program can take their name.
#
# A process that ends while the sample is taken may or may not be in its parent's
# counter already, so its time could be counted twice or taken off twice. The
# function fails when that happened to more than a tenth of a second of work, and
# take_sample then starts over.
# One awk reads it all, since a slow scan would itself be a load, and would
# stretch the time measured for some processes.
read_counters() {
    local tag="$1" order="$2"
    LC_ALL=C ps -eo pid= --sort="$order" | LC_ALL=C awk -v tag="$tag" -v hz="$(getconf CLK_TCK)" '
    { pid[NR] = $1 }
    # The clock is read after the listing, which is then no part of the sample
    END {
        getline < "/proc/uptime"; uptime = $1
        while ((getline < "/proc/stat") > 0) {
            # user nice system idle iowait irq softirq steal …; the last is the
            # time a virtual machine host took, so it is no work done here
            if ($1 == "cpu") busy = $2 + $3 + $4 + $7 + $8
            if ($1 == "processes") forks = $2
        }
        printf "%s cpu %s %.0f %.0f\n", tag, uptime, busy, forks

        for (i = 1; i in pid; i++) {
            # All lines, as a process can put a newline in its own name; none
            # if the process has ended
            file = "/proc/" pid[i] "/stat"
            stat = ""
            while ((getline line < file) > 0) stat = stat line " "
            close(file)
            # The name may hold spaces and parentheses: fields count from the last ")"
            if (!match(stat, /^.*\) /)) continue
            split(substr(stat, RLENGTH + 1), f, " ")
            reaper = (pid[i] == 1)
            if (f[2] == 1 && index(stat, "(systemd)")) {
                exe = ""
                link = "readlink /proc/" pid[i] "/exe 2>/dev/null"
                link | getline exe
                close(link)
                # An upgrade replaces the file under the running manager
                sub(/ \(deleted\)$/, "", exe)
                reaper = (exe == "/usr/lib/systemd/systemd" || exe == "/lib/systemd/systemd")
            }
            printf "%s proc %d %d %s %.0f %.0f %d\n", tag, pid[i], f[2], f[20],
                f[12] + f[13], f[12] + f[13] + f[14] + f[15], reaper
            if (f[12] + f[13] + f[14] + f[15] > hz / 10) check[file]
        }
        for (file in check) {
            if ((getline line < file) <= 0) exit 1
            close(file)
        }
    }'
}

# Print a sample. The order of reading keeps small the error of a machine where
# processes end faster than a sample can be taken: with children before their
# parents in the first sample, and after them in the second, a child's time can
# be missed but is not counted as new.
take_sample() {
    local sample="" try
    for try in 1 2 3; do
        sample=$(read_counters "$@") && break
    done
    printf "%s\n" "$sample"
}

# Turn the two samples on stdin into loads, in % of one core:
#   total <load> <processes started per second>
#   own <pid> <load>    the process's own work
#   who <pid> <load>    a process that explains part of the load
#
# When a child is reaped, its time moves into its parent's "reaped children"
# counter. Summed over a process and all its descendants, the time is therefore
# conserved, and the sum's growth is the work done in that tree, by processes
# that have already ended included. A process that ended between the samples had
# time from before the first one, which its parent's counter now holds too: that
# part is taken off its nearest ancestor still running.
#
# A process's own work is certain; only the growth of its "reaped children"
# counter needs that correction, so the two are kept apart and no correction
# lowers the former.
analyse_samples() {
    LC_ALL=C awk -v hz="$(getconf CLK_TCK)" '
    # Work in the tree of p that no process below it was named for
    function unexplained(p,    n, i, kid, sum) {
        sum = own[p] + reaped[p]
        n = split(kids[p], kid, " ")
        for (i = 1; i <= n; i++) sum += unexplained(kid[i])
        if (p == 0) return sum
        # What a manager adopted is not its doing, but its own work is
        if (reaper[p]) {
            if (own[p] < threshold) return sum
            printf "who %d %.1f\n", p, own[p] * scale
            return sum - own[p]
        }
        if (sum < threshold) return sum
        printf "who %d %.1f\n", p, sum * scale
        return 0
    }
    $2 == "cpu" { up[$1] = $3; ticks[$1] = $4; forks[$1] = $5; next }
    $1 == "a"   { a_parent[$3] = $4; a_start[$3] = $5; a_own[$3] = $6; a_reaped[$3] = $7 - $6; next }
    {
        parent[$3] = $4; own[$3] = $6; reaped[$3] = $7 - $6; reaper[$3] = $8
        # The start time tells a process from a later one given the same PID
        if (($3 in a_start) && a_start[$3] == $5) {
            same[$3] = 1
            own[$3] -= a_own[$3]
            reaped[$3] -= a_reaped[$3]
        }
    }
    END {
        seconds = up["b"] - up["a"]
        if (seconds <= 0) exit 1
        scale = 100 / hz / seconds
        busy = ticks["b"] - ticks["a"]
        # A tenth of a core, or of the load where that is more
        threshold = (busy > hz * seconds ? busy : hz * seconds) / 10

        for (p in a_start) {
            if (p in same) continue
            q = a_parent[p]
            # Bounded, since a PID reused while the sample was taken could make a loop
            for (hops = 0; hops < 1000 && (q in a_start) && !(q in same); hops++) q = a_parent[q]
            # Less growth than that time means it never arrived: the parent
            # ignores its children, or another process adopted this one
            earlier = a_own[p] + a_reaped[p]
            if ((q in same) && reaped[q] >= earlier) reaped[q] -= earlier
        }
        for (p in parent) {
            # More than the whole machine did: an adopted process brought a past
            # that could not be taken off, so the figure means nothing
            if (reaped[p] > busy * 1.2 + threshold) reaped[p] = 0
            q = (parent[p] in parent) ? parent[p] : 0
            kids[q] = kids[q] " " p
            if (own[p] > 0) printf "own %d %.1f\n", p, own[p] * scale
        }
        unexplained(0)
        printf "total %.1f %.0f\n", busy * scale, (forks["b"] - forks["a"]) / seconds
    }'
}

# ── Heat ─────────────────────────────────────────────────────────────────────

THROTTLE_COUNT=/sys/devices/system/cpu/cpu0/thermal_throttle/package_throttle_count

# Print how often the CPU has throttled since boot; nothing if not reported
throttle_count() {
    local count=""
    { read -r count < "$THROTTLE_COUNT"; } 2>/dev/null || true
    printf "%s" "$count"
}

# Print the CPU's temperature in °C; nothing if not reported. Only the CPU's own
# sensor is read: other drivers may report made-up values for the same machine.
cpu_temperature() {
    local dir name label_file label value
    for dir in /sys/class/hwmon/hwmon*; do
        { read -r name < "$dir/name"; } 2>/dev/null || continue
        [[ "$name" == coretemp ]] || continue
        for label_file in "$dir"/temp*_label; do
            { read -r label < "$label_file"; } 2>/dev/null || continue
            [[ "$label" == "Package id 0" ]] || continue
            { read -r value < "${label_file%_label}_input"; } 2>/dev/null || return 0
            printf "%d" $(( value / 1000 ))
            return 0
        done
    done
}

# ── Measure ──────────────────────────────────────────────────────────────────

loads=""
if ! $average; then
    throttled_before=$(throttle_count)
    sample_a=$(take_sample a -start_time)
    sleep "$SAMPLE_SECONDS"
    sample_b=$(take_sample b start_time)
    throttled_after=$(throttle_count)
    temperature=$(cpu_temperature)
    loads=$(printf "%s\n%s\n" "$sample_a" "$sample_b" | analyse_samples)

    # Tabs in a command or directory are control characters, so they are already
    # replaced and cannot be taken for a separator.
    if $culprits; then
        while read -r _ pid load; do
            [[ -n "$pid" ]] || continue
            read_command "$pid" || continue  # it may have ended since
            dir="$(readlink "/proc/$pid/cwd" 2>/dev/null || true)"
            strip_controls dir
            printf "%s\t%s\t%s\t%s\n" "$load" "$pid" "$dir" "$cmd"
        done < <(awk '$1 == "who"' <<< "$loads" | LC_ALL=C sort -k3,3nr)
        exit 0
    fi

    total_load=0 new_processes=0
    while read -r kind first second; do
        case "$kind" in
            total) total_load="$first"; new_processes="$second" ;;
        esac
    done <<< "$loads"

    # Heat line: each part only where the machine reports it
    heat=""
    [[ -n "$temperature" ]] && heat="CPU ${temperature} °C, "
    if [[ -n "$throttled_before" && -n "$throttled_after" ]]; then
        if (( throttled_after > throttled_before )); then
            heat+="throttling now, "
        else
            heat+="no throttling seen, "
        fi
    fi
    # The kernel counts new threads in the same figure
    printf "%s%s new processes and threads/s\n" "$heat" "$new_processes"

    printf "\nCPU time by process subtree (last %d seconds, reaped children included)\n" "$SAMPLE_SECONDS"
    printf "%7s  %8s   %s\n" "CORE%" "PID" "Command and directory"
    while read -r _ pid load; do
        [[ -n "$pid" ]] || continue
        read_command "$pid" || cmd="(ended)"
        # Another user's process does not show its directory
        dir="$(readlink "/proc/$pid/cwd" 2>/dev/null || true)"
        strip_controls dir
        printf -v line "%6s%%  %8d   %s" "$load" "$pid" "$cmd"
        print_cut "$line"
        printf -v line "%20s%s" "" "in ${dir:--}"
        print_cut "$line"
    done < <(awk '$1 == "who"' <<< "$loads" | LC_ALL=C sort -k3,3nr)
    printf "\n"
fi

# Print "<pid> <CPU%>" for each process, by the chosen way of measuring
process_loads() {
    if $average; then
        LC_ALL=C ps -eo pid=,pcpu=
    else
        awk '$1 == "own" { print $2, $3 }' <<< "$loads"
    fi
}

# ── Usage by process name ────────────────────────────────────────────────────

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
    strip_controls name
    strip_controls path

    CPU_X10_BY_PID["$pid"]=$cpu_int
    CPU_SUM_X10["$name"]=$(( ${CPU_SUM_X10["$name"]:-0} + cpu_int ))

    current_path="${PATH_BY_NAME["$name"]:-}"
    if [[ -z "$current_path" || "$current_path" == "$name" || ( "$current_path" != /* && "$path" == /* ) ]]; then
        PATH_BY_NAME["$name"]="$path"
    fi
done < <(process_loads)

{
    for name in "${!CPU_SUM_X10[@]}"; do
        printf "%s\034%s\034%s\n" \
            "${CPU_SUM_X10[$name]}" \
            "$name" \
            "${PATH_BY_NAME[$name]:-$name}"
    done
} | LC_ALL=C sort -t$'\034' -k1,1nr | LC_ALL=C awk -F'\034' -v nproc="$nproc_count" -v total="${total_load:-}" '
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
    listed  += core_pct

    printf "%6.1f%%  %4.1f%%  %-22.22s   %s\n", core_pct, sys_pct, name, path
}
END {
    # The load that was measured but belongs to no process listed. Averages have
    # no measured total to compare with.
    if (total != "") {
        rest = (total > listed) ? total - listed : 0
        printf "%6.1f%%  %4.1f%%  %-22s   %s\n", rest, rest / nproc, "everything else", "ended processes, and work no process accounts for"
    }
    print sep
}'

# Print the busiest processes one by one, with their full command
BUSIEST_COUNT=5

printf "\nBusiest processes\n%7s  %8s   %s\n" "CORE%" "PID" "Command"
while read -r cpu_x10 pid; do
    read_command "$pid" || continue  # it may have ended since it was listed
    printf -v line "%5d.%d%%  %8d   %s" $(( cpu_x10 / 10 )) $(( cpu_x10 % 10 )) "$pid" "$cmd"
    print_cut "$line"
done < <(
    for pid in "${!CPU_X10_BY_PID[@]}"; do
        printf "%d %d\n" "${CPU_X10_BY_PID[$pid]}" "$pid"
    done | LC_ALL=C sort -k1,1nr | awk -v n="$BUSIEST_COUNT" 'NR <= n'
)

# Print the utilization as a % of total CPU capacity: as measured, or from the
# load average
if $average; then
    read -r avg1 _ < /proc/loadavg
    utilized=$(awk "BEGIN { printf \"%.0f\", $avg1 / $nproc_count * 100 }")
else
    utilized=$(LC_ALL=C awk "BEGIN { printf \"%.0f\", $total_load / $nproc_count }")
fi
printf "\nSystem CPU (%d cores)  |  ~%d%% utilized\n" \
    "$nproc_count" "$utilized"
