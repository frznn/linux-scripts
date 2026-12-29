#!/bin/bash
set -euo pipefail
#
# Regression test of ps-cpu: it must show the load of the moment, the work of
# processes that end before they can be listed included.
#
# Each case starts a load of about one core and compares what ps-cpu shows for
# it with what the kernel charged to it meanwhile, read from /proc by the test.
#
# Usage: tests/ps-cpu.sh [<ps-cpu script to test>]
# Takes about a minute. Prints one line per check; exits 1 if any fails, and
# 77 (skipped) if none failed but the machine was too busy for some of them:
# ps-cpu leaves out a load below a tenth of the whole, so its absence then says
# nothing.

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ps_cpu="${1:-$here/../utils/ps-cpu.sh}"
hz=$(getconf CLK_TCK)
work_dir="$(mktemp -d)"
load_pid=""
failed=0
skipped=0

stop_load() {
    [[ -n "$load_pid" ]] || return 0
    kill -9 "$load_pid" 2>/dev/null || true
    wait "$load_pid" 2>/dev/null || true
    load_pid=""
}
trap 'stop_load; rm -rf "$work_dir"' EXIT

check() {  # <description> <command…>
    local what="$1"; shift
    if "$@"; then
        printf "ok    %s\n" "$what"
    elif too_busy; then
        printf "skip  %s: the machine is too busy\n" "$what"; skipped=1
    else
        printf "FAIL  %s\n" "$what"; failed=1
    fi
}

# Start a load in a directory of its own. Every load ends by itself after 30
# seconds, so that a killed test leaves nothing running.
start_load() {  # <bash command> [<its first argument>]
    ( cd "$work_dir" && exec bash -c "$1" ps-cpu-test-load "${2:-}" ) &
    load_pid=$!
}

# Print "<uptime in s> <ticks charged to the load and its reaped children> <to
# the load alone>"
charged() {
    local uptime stat
    local -a f
    read -r uptime _ < /proc/uptime
    stat="$(< "/proc/$load_pid/stat")"
    read -ra f <<< "${stat##*) }"
    printf "%s %d %d\n" "$uptime" $(( f[11] + f[12] + f[13] + f[14] )) $(( f[11] + f[12] ))
}

# Run ps-cpu on the current load. Sets $output; $shown, the highest load listed
# for the load's PID, and $named, its load in the first table alone; $real and
# $real_own, what the kernel charged to it with and without its reaped children.
# Loads are in % of one core.
measure() {
    local before after
    before=$(charged)
    output=$("$ps_cpu")
    after=$(charged)
    read -r shown named < <(LC_ALL=C awk -v pid="$load_pid" '
        /^CPU time by process subtree/ { first = 1 }
        /SYS%/                         { first = 0 }
        $1 ~ /%$/ && $2 == pid { if ($1 + 0 > max) max = $1 + 0; if (first) named = $1 + 0 }
        END { print max + 0, named + 0 }' <<< "$output")
    read -r real real_own < <(LC_ALL=C awk -v hz="$hz" '{ t[NR] = $1; all[NR] = $2; own[NR] = $3 }
        END { k = 100 / hz / (t[2] - t[1]); printf "%.1f %.1f\n", (all[2] - all[1]) * k, (own[2] - own[1]) * k }
        ' <<< "$before"$'\n'"$after")
}

# Is the load close to or below the tenth of the whole that ps-cpu lists?
too_busy() {
    local used
    used=$(sed -n 's/.*~\([0-9]*\)% utilized.*/\1/p' <<< "$output")
    LC_ALL=C awk -v r="$real_own" -v a="$real" -v total=$(( ${used:-0} * $(nproc) )) \
        'BEGIN { exit !((a > r ? a : r) < total / 10 * 1.3) }'
}

# The two windows differ by the time ps-cpu takes to start and print
between() {  # <value> <reference> <lowest ratio> <highest ratio>
    LC_ALL=C awk -v s="$1" -v r="$2" -v lo="$3" -v hi="$4" 'BEGIN { exit !(s > r * lo && s < r * hi) }'
}
about_right() { between "$shown" "$real" 0.75 1.25; }

start_load 'while (( SECONDS < 30 )); do /bin/true; done'
sleep 1
measure
check "a burst of short-lived processes: their parent shows $shown%, really $real%" about_right
check "the parent's working directory is shown" grep -qF "in $work_dir" <<< "$output"
# The by-name table ends with what its rows leave out: here the burst, whose
# processes are never listed, less what the parent does itself.
rest_closes_table() {
    LC_ALL=C awk -v real="$real" -v own="$real_own" '
        /SYS%/ { table = 1; next }
        /^─/   { if (table && ++rules == 2) table = 0; last = previous }
        table  { previous = $0 }
        END { split(last, f, " "); lost = real - own
              exit !(last ~ /everything else/ && f[1] + 0 > lost * 0.7) }' <<< "$output"
}
check "the by-name table ends with the work of ended processes" rest_closes_table
# Another program's view of the same load: four fields, and nothing else printed.
# $output stays the full report, which too_busy reads.
listed=$("$ps_cpu" --culprits) || listed="failed"
culprit_listed() {
    awk -F'\t' -v pid="$load_pid" -v dir="$work_dir" '
        NF != 4 || $1 !~ /^[0-9]+\.[0-9]$/ { bad = 1 }
        $2 == pid && $3 == dir && $4 ~ /ps-cpu-test-load/ { found = 1 }
        END { exit !(found && !bad) }' <<< "$listed"
}
check "--culprits lists it in four fields, with its directory and command" culprit_listed
stop_load

start_load 'while (( SECONDS < 30 )); do bash -c "/bin/true; (/bin/true); /bin/true"; done'
sleep 1
measure
check "a nested burst: the lowest lasting process shows $shown%, really $real%" about_right
stop_load

# Idle first, so that its average since it started stays far below its load now
start_load 'sleep 6; while (( SECONDS < 30 )); do :; done'
sleep 7
measure
check "a process that has just become busy shows $shown%, really $real%" about_right
stop_load

# The remaining cases have a child that ends during the measurement, about 5
# seconds of its work being from before it. perl, since bash always reaps.
busy_parent() {  # <what the parent does about its children's exit>
    start_load "exec perl -MTime::HiRes=time -e '
        \$SIG{CHLD} = q($1);
        my \$end = time + 7;
        if (!fork) { 1 while time < \$end; exit }
        \$end += 20;
        while (time < \$end) { waitpid(-1, 1) if q($1) eq q(DEFAULT) }'"
    sleep 5
    measure
    # The child's earlier work must not make the load look large enough to be listed
    real="$real_own"
}

busy_parent DEFAULT
check "a child reaped meanwhile: only its present work is added ($named%, the parent alone $real_own%)" \
    between "$named" "$real_own" 1.15 2.1
stop_load

busy_parent IGNORE
check "a child whose time the kernel drops: its parent's own work stays ($named%, really $real_own%)" \
    between "$named" "$real_own" 0.75 1.25
stop_load

# A child that ends while the first sample is being read, after its own record
# and before its parent's. A stand-in for ps stretches that moment: its first
# listing opens with the child and goes on with a second's worth of other reads.
mkdir "$work_dir/bin"
cat > "$work_dir/bin/ps" <<'EOF'
#!/bin/bash
PATH="${PATH#*:}"
if mkdir "$FIRST_LISTING" 2>/dev/null; then
    pgrep -o -P "$LOAD_PID"
    for (( i = 0; i < 60000; i++ )); do echo "$$"; done
fi
exec ps "$@"
EOF
chmod +x "$work_dir/bin/ps"
start_load '( end=$(( ${EPOCHREALTIME/[.,]/} + 2300000 ))
              while (( ${EPOCHREALTIME/[.,]/} < end )); do :; done ) &
            while (( SECONDS < 30 )); do /bin/true; done'
sleep 1.7
FIRST_LISTING="$work_dir/listed" LOAD_PID="$load_pid" PATH="$work_dir/bin:$PATH" measure
# The kernel's figure holds the child's earlier work, so the reference is the
# whole core that the parent's own loop uses
real=100
check "a child reaped while the sample is read is not taken off twice ($named%, really about 100%)" \
    between "$named" 100 0.7 1.3
stop_load

# The name is the program's to choose, so it must not hide it
start_load 'exec perl -e '\''$0 = "systemd"; my $end = time + 20; 1 while time < $end'\'''
sleep 1
measure
check "a process that calls itself systemd is named ($named%, really $real%)" between "$named" "$real" 0.75 1.25
stop_load

# ESC, and the one-character form of "ESC [", in the arguments and the directory
bad=$'x\e[31m\xc2\x9b31m\xff'
mkdir "$work_dir/$bad"
start_load "cd \"\$1\"; exec -a 'arg-$bad' bash -c 'while (( SECONDS < 20 )); do :; done'" "$bad"
sleep 1
measure
no_controls() {
    grep -q "arg-x" <<< "$output" && ! LC_ALL=C grep -q $'\e\|\xc2\x9b' <<< "$output"
}
check "control characters do not reach the terminal" no_controls
stop_load

start_load 'exec perl -e '\''$0 = "arg-x\e[31m"; my $end = time + 20; 1 while time < $end'\'
sleep 1
measure
check "nor do those in a process's own name" no_controls
stop_load

(( failed == 0 && skipped == 1 )) && exit 77
exit "$failed"
