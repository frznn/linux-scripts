#!/bin/bash
#
# clean — free disk space on an Ubuntu-family desktop.
#
# Runs a fixed list of cleanup steps, each on its own: one that fails, or whose
# tool is not installed, does not stop the others. The commands' output is
# hidden; a summary at the end says what each step removed and how much space
# came back. Nothing is asked, except for the sudo password.
#
# Usage: clean.sh [--verbose]
#   -v, --verbose   show the output of every command as it runs
#   -h, --help      show this help
#
# Exit codes: 0 every step done or skipped · 1 a step failed, or no sudo · 2 wrong usage
#
# CLEAN_ROOT (for the tests) is put before /home, /root and /var/log.

set -uo pipefail

root="${CLEAN_ROOT:-}"
verbose=0

# ---- Helpers for the steps --------------------------------------------------
# A step is a function that runs in a subshell under `set -e`. It calls `report`
# with what it removed, `nothing` or `skip` where there was no work (both end
# the step), or fails; the line it prints last is then shown as the reason,
# after what it reported. A loop goes on past an item that fails, and the step
# fails at its end with that item's message (`fail_with`).

report()  { printf 'done\t%s\n' "$*" > "$result"; }
nothing() { printf 'none\tnothing to remove\n' > "$result"; exit 0; }
skip()    { printf 'none\tskipped: %s\n' "$*" > "$result"; exit 0; }
need()    { command -v "$1" > /dev/null || skip "$1 not installed"; }
fail_with() { echo "$*"; exit 1; }
one_line() { tr '\n' ' ' | sed 's/ *$//'; }

# Purge the named packages, and only them: apt also removes whatever depends on
# a package it purges, a kernel metapackage for one, and may install something
# in its place. Since nobody is asked, a plan that goes further is refused.
purge_exactly() {
    local plan extra
    plan=$(LC_ALL=C apt-get -s purge "$@")
    extra=$(awk -v asked="$*" '
        BEGIN { n = split(asked, a, " ")
                for (i = 1; i <= n; i++) { sub(/:.*/, "", a[i]); ok[a[i]] = 1 } }
        $1 == "Inst" { print "install " $2 }
        $1 == "Remv" || $1 == "Purg" { p = $2; sub(/:.*/, "", p)
                                       if (!(p in ok)) print "remove " $2 }
    ' <<< "$plan" | sort -u | one_line)
    if [[ -n "$extra" ]]; then
        echo "nothing purged: apt would also $extra"
        return 1
    fi
    sudo env DEBIAN_FRONTEND=noninteractive apt-get -y purge "$@"
}

# ---- Steps ------------------------------------------------------------------

# Keeps the running kernel and the newest installed one of each flavour, which
# may be waiting for a reboot. Metapackages carry no kernel version in their
# name, so they are never in the list. A version with a held package stays whole,
# since apt cannot remove the rest of it alone.
clean_kernels() {
    need dpkg-query
    local version='[0-9]+\.[0-9]+\.[0-9]+-[0-9]+' running installed keep old
    [[ "$(uname -r)" =~ ^$version ]] || skip "running kernel not recognised"
    running="${BASH_REMATCH[0]}"

    # "<state> <version> <flavour> <package>", oldest version first. "ii" is
    # installed, "rc" removed with its configuration left, and "h…" held. The
    # common headers of some kernels are named linux-hwe-6.8-headers-<version> or
    # linux-lowlatency-headers-<version>.
    installed=$(dpkg-query -W -f '${db:Status-Abbrev} ${Package}\n' |
        sed -nE "s/^(ii|rc|h.) +(linux-(image|headers|modules|[a-z][a-z0-9.-]*-headers)-(.*-)?($version)(-.*)?)\$/\1 \5 _\6 \2/p" |
        sort -V -k2,2)
    keep=$(awk '$1 == "ii" && $4 ~ /^linux-image-/ { newest[$3] = $2 }
                $1 ~ /^h/ { print $2 }
                END { for (f in newest) print newest[f] }' <<< "$installed" | one_line)
    [[ -n "$keep" ]] || skip "no installed kernel package found"
    old=$(awk -v keep="$running $keep" '
        BEGIN { n = split(keep, k, " "); for (i = 1; i <= n; i++) kept[k[i]] = 1 }
        NF && !($2 in kept)' <<< "$installed")
    [[ -n "$old" ]] || nothing

    local packages
    mapfile -t packages < <(awk '{ print $4 }' <<< "$old")
    purge_exactly "${packages[@]}"
    report "removed $(awk '{ print $2 }' <<< "$old" | uniq | one_line)"
}

clean_orphans() {
    need deborphan
    local list packages
    list=$(deborphan)
    [[ -n "$list" ]] || nothing
    mapfile -t packages <<< "$list"
    purge_exactly "${packages[@]}"
    report "removed ${#packages[@]}: ${packages[*]}"
}

# No `apt autoremove`: it removes too much (build-essential, for one).
clean_apt() {
    need apt-get
    sudo apt-get clean
    report "cleared"
}

# Rotated logs only. A service goes on writing to a live log that is deleted, so
# its space would not come back. A number after a digit is no rotation but part
# of a name, such as an address. installer and dist-upgrade hold records of the
# system's packages, not rotated logs. The journal is the next step.
clean_logs() {
    local deleted
    deleted=$(sudo find "$root/var/log" -regextype posix-extended \
        -type f -regex '.*(\.gz|\.old|[^0-9]\.[0-9]{1,2})' \
        ! -path "$root/var/log/dist-upgrade/*" \
        ! -path "$root/var/log/installer/*" ! -path "$root/var/log/journal/*" -print -delete)
    [[ -n "$deleted" ]] || nothing
    echo "$deleted"
    report "removed $(wc -l <<< "$deleted") rotated files"
}

clean_journal() {
    need journalctl
    sudo journalctl --vacuum-time=7days
    report "kept the last 7 days"
}

# Each trash is emptied as the user it belongs to, never as root: a link in
# somebody's home would otherwise point root at any directory to empty. A folder
# of root's in /home is nobody's home, and may be open to others, so it is left.
clean_trash() {
    local home owner dir found emptied=0 error=""
    cd /    # find must be able to return to where it started, as any user
    for home in "$root"/home/* "$root/root"; do
        [[ -d "$home" ]] || continue
        owner=$(stat -c %U "$home")
        [[ "$owner" != root || "$home" == "$root/root" ]] || continue
        for dir in files info expunged; do
            dir="$home/.local/share/Trash/$dir"
            sudo -u "$owner" test -d "$dir" || continue
            found=$(sudo -u "$owner" find "$dir/" -mindepth 1 -maxdepth 1) ||
                { error="cannot read $dir"; continue; }
            [[ -n "$found" ]] || continue
            if sudo -u "$owner" find "$dir/" -mindepth 1 -maxdepth 1 \
                -exec rm -rf --one-file-system -- {} +
            then emptied=1
            else error="could not empty $dir"
            fi
        done
    done
    (( ! emptied )) || report "emptied"
    [[ -z "$error" ]] || fail_with "$error"
    (( emptied )) || nothing
}

# A running program can write here meanwhile, which makes the removal of its
# folder fail with "Directory not empty". That alone is no failure of the step:
# the summary says what is left. Any other error is one.
clean_cache() {
    local cache="$HOME/.cache/" found errors other left
    [[ -d "$cache" ]] || nothing
    found=$(find "$cache" -mindepth 1 -maxdepth 1)
    [[ -n "$found" ]] || nothing
    errors=$(LC_ALL=C find "$cache" -mindepth 1 -maxdepth 1 \
        -exec rm -rf --one-file-system -- {} + 2>&1) || true
    [[ -z "$errors" ]] || echo "$errors"
    other=$(grep -v 'Directory not empty$' <<< "$errors") || true
    [[ -z "$other" ]] || fail_with "$(tail -n 1 <<< "$other")"
    left=$(find "$cache" -mindepth 1 | wc -l) || true
    if (( left )); then report "cleared, except $left entries in use"; else report "cleared"; fi
}

clean_npm() {
    need npm
    npm cache clean --force
    report "cleared"
}

# An old revision is a disabled one of a snap that also has an active one. A
# snap the user disabled has none: removing its revision would remove the snap.
clean_snaps() {
    need snap
    local list old name revision output removed="" error=""
    list=$(LC_ALL=C snap list --all)
    old=$(awk 'NR > 1 { if ($NF ~ /disabled/) disabled[++n] = $1 " " $3; else active[$1] = 1 }
               END { for (i = 1; i <= n; i++) { split(disabled[i], s, " ")
                                                if (s[1] in active) print disabled[i] } }' <<< "$list")
    [[ -n "$old" ]] || nothing
    while read -r name revision; do
        if output=$(sudo snap remove "$name" --revision="$revision" 2>&1 < /dev/null)
        then removed+=" $name ($revision)"
        else error="${output:-could not remove $name ($revision)}"
        fi
        echo "$output"
    done <<< "$old"
    [[ -z "$removed" ]] || report "removed$removed"
    [[ -z "$error" ]] || fail_with "$error"
}

clean_spotify() {
    local cache="$HOME/snap/spotify/common/.cache/spotify"
    [[ -d "$cache" ]] || skip "not installed"
    [[ -e "$cache/Browser" || -e "$cache/Data" || -e "$cache/Storage" ]] || nothing
    rm -rf -- "$cache/Browser" "$cache/Data" "$cache/Storage"
    report "cleared"
}

clean_rust() {
    need rustup
    local toolchain output removed="" error=""
    for toolchain in "${RUSTUP_HOME:-$HOME/.rustup}"/toolchains/nightly-*; do
        [[ -e "$toolchain" ]] || continue
        if output=$(rustup toolchain remove "${toolchain##*/}" 2>&1)
        then removed+=" ${toolchain##*/}"
        else error="${output:-could not remove ${toolchain##*/}}"
        fi
        echo "$output"
    done
    [[ -z "$removed" ]] || report "removed$removed"
    [[ -z "$error" ]] || fail_with "$error"
    [[ -n "$removed" ]] || nothing
}

# ---- Running the steps ------------------------------------------------------

# Free bytes on the filesystems that hold the system and the home, each counted
# once. Measuring the disk covers every step the same way; another program that
# writes meanwhile shows in the figure.
free_bytes() {
    sync -f / /boot /var /home "$HOME" 2> /dev/null
    df -B1 --output=source,avail / /boot /var /home "$HOME" 2> /dev/null |
        awk 'NR > 1 && !seen[$1]++ { sum += $2 } END { printf "%.0f\n", sum }'
}

human() {
    awk -v b="$1" 'BEGIN {
        if (b >= 1e9)      printf "%.1f GB", b / 1e9
        else if (b >= 1e6) printf "%.0f MB", b / 1e6
        else               printf "%.0f kB", b / 1e3 }'
}

summary=()
failed=0

run_step() {  # <name> <function>
    local name="$1" step="$2" before="$free_now" freed status state="" text="" size=""
    : > "$result"
    if (( verbose )); then
        printf '\n== %s\n' "$name"
        ( set -e; "$step" ) 2>&1 | tee "$log"
        status=${PIPESTATUS[0]}
    else
        [[ -t 1 ]] && printf '\r\033[K%s…' "$name"
        ( set -e; "$step" ) > "$log" 2>&1
        status=$?
        [[ -t 1 ]] && printf '\r\033[K'
    fi
    free_now=$(free_bytes)

    IFS=$'\t' read -r state text < "$result"
    if (( status != 0 )); then
        failed=1
        state=failed
        text="${text:+$text; }FAILED: $(grep -v '^[[:space:]]*$' "$log" | tail -n 1 | tr -d '[:cntrl:]')"
    fi
    # A step that failed half-way may have freed something too.
    freed=$(( free_now - before ))
    if [[ "$state" != none ]] && (( freed > 0 )); then
        size=$(human "$freed")
    fi
    summary+=("$(printf '%-16s %8s  %s' "$name" "$size" "$text")")
}

usage() { sed -n '3,/^# Exit codes/{s/^# \{0,1\}//;p}' "$0"; }

for arg in "$@"; do
    case "$arg" in
        -v|--verbose) verbose=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "clean: unknown option '$arg' (see --help)" >&2; exit 2 ;;
    esac
done

# As root, $HOME and the caches would be root's.
if (( EUID == 0 )); then
    echo "clean: run it as your own user, without sudo; it asks for the password itself" >&2
    exit 2
fi
if ! sudo -v; then
    echo "clean: nothing was cleaned: sudo is needed for packages and logs" >&2
    exit 1
fi

work_dir=$(mktemp -d) || exit 1
trap 'rm -rf "$work_dir"' EXIT
trap 'exit 130' INT TERM
log="$work_dir/log"
result="$work_dir/result"
cd "$HOME" || exit 1    # npm and rustup read settings from the current directory

free_start=$(free_bytes)
free_now=$free_start
run_step "Old kernels"     clean_kernels
run_step "Orphan packages" clean_orphans
run_step "APT cache"       clean_apt
run_step "Rotated logs"    clean_logs
run_step "Journal"         clean_journal
run_step "Trash"           clean_trash
run_step "User cache"      clean_cache
run_step "npm cache"       clean_npm
run_step "Snap revisions"  clean_snaps
run_step "Spotify cache"   clean_spotify
run_step "Rust nightlies"  clean_rust

(( verbose )) && printf '\n== Summary\n'
printf '%s\n' "${summary[@]}"
# The net change of the whole run, so it can differ from the sum of the steps.
freed=$(( free_now - free_start ))
if (( freed >= 0 )); then printf '\nFreed %s\n' "$(human "$freed")"
else printf '\nFreed nothing: other programs wrote %s more than was removed\n' "$(human "$(( -freed ))")"
fi
if (( failed )); then
    echo "Some steps failed; --verbose shows their whole output."
    exit 1
fi
