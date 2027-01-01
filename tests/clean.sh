#!/bin/bash
set -uo pipefail
#
# Regression test of cleanup/clean.sh: each step deletes what it should and
# nothing else, and the summary says so.
#
# Nothing real can be touched: PATH holds only a folder with stand-ins for sudo,
# apt-get, snap and the like and links to the basic tools, so a command the
# script should not find fails instead of running; files are in a temporary tree.
#
# Usage: tests/clean.sh [<clean.sh to test>]
# Prints one line per check; exits 1 if any fails.

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
clean="$(realpath "${1:-$here/../cleanup/clean.sh}")"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
failed=0

check() {  # <description> <command…>
    local what="$1"; shift
    if "$@"; then printf 'ok    %s\n' "$what"
    else printf 'FAIL  %s\n' "$what"; failed=1; fi
}
not() { ! "$@"; }
said() { grep -qE -- "$1" "$T/out"; }
called() { grep -qE -- "$1" "$T/calls"; }

stub() {  # <name>, its body on stdin
    { echo '#!/bin/bash'; echo 'echo "${0##*/} $*" >> "$T/calls"'; cat; } > "$T/bin/$1"
    chmod +x "$T/bin/$1"
}

# A fresh tree where every step has something to remove.
setup() {
    T=$(mktemp -d "$work_dir/case.XXXX"); export T
    mkdir "$T/bin"; : > "$T/calls"
    local tool
    for tool in bash awk cat env find grep mktemp rm sed sort stat sync tail tee test tr uniq wc; do
        ln -s "$(PATH=/usr/bin:/bin type -P "$tool")" "$T/bin/$tool"
    done

    # Packages: "<state> <name>" per line.
    cat > "$T/packages" <<'P'
ii  bash
ii  linux-generic
ii  linux-image-generic
ii  linux-headers-5.15.0-71
ii  linux-headers-5.15.0-71-generic
ii  linux-image-5.15.0-71-generic
ii  linux-modules-5.15.0-71-generic
ii  linux-modules-extra-5.15.0-71-generic
rc  linux-image-5.15.0-60-generic
hi  linux-image-5.15.0-50-generic
ii  linux-modules-5.15.0-50-generic
ii  linux-hwe-5.15-headers-5.15.0-71
ii  linux-lowlatency-hwe-5.15-headers-5.15.0-71
ii  linux-image-5.15.0-76-generic
ii  linux-modules-5.15.0-76-generic
ii  linux-headers-5.15.0-100
ii  linux-image-5.15.0-100-generic
ii  linux-image-5.15.0-80-lowlatency
P
    stub uname <<< 'echo 5.15.0-76-generic'
    stub dpkg-query <<< 'cat "$T/packages"'
    # As another user, a command cannot start in this user's home: Ubuntu makes
    # homes private. Who ran it is kept for the calls made on that user's behalf.
    stub sudo <<'S'
[[ "$1" == -v ]] && exit "${SUDO_STATUS:-0}"
if [[ "$1" == -u ]]; then
    [[ "$PWD" != "$HOME"* ]] || { echo "cannot enter $PWD"; exit 1; }
    shift 2
fi
exec "$@"
S
    # A simulation lists the packages asked for, and $APT_EXTRA.
    stub apt-get <<'S'
if [[ "$1" == -s ]]; then
    shift 2; printf 'Purg %s [1]\n' "$@"
    [[ -z "${APT_EXTRA:-}" ]] || echo "$APT_EXTRA"
fi
echo "noise from apt"
S
    stub deborphan <<< 'printf "liborphan1\nliborphan2:i386\n"'
    stub journalctl <<< ':'
    stub npm <<< 'echo "npm warn"; echo "npm broke" >&2; exit "${NPM_STATUS:-0}"'
    stub rustup <<< 'rm -r "$HOME/.rustup/toolchains/$3"'
    stub snap <<'S'
[[ "$1" == list ]] || exit 0
cat <<'L'
Name   Version  Rev  Tracking  Publisher  Notes
core   1        10   stable    x          base,disabled
core   2        11   stable    x          base
alone  1        5    stable    x          disabled
L
S
    # Every measure finds 5 MB more than the one before.
    stub df <<'S'
n=$(( $(cat "$T/df" 2>/dev/null || echo 0) + 5000000 )); echo "$n" > "$T/df"
printf 'Filesystem Avail\n/dev/a %s\n/dev/a %s\n' "$n" "$n"
S

    export CLEAN_ROOT="$T/root" HOME="$T/root/home/me"
    local log="$CLEAN_ROOT/var/log"
    mkdir -p "$log/installer" "$log/journal" "$log/app" "$CLEAN_ROOT/root" \
        "$HOME/.cache/app/deep" "$HOME/.local/share/Trash/files/dir" "$HOME/.local/share/Trash/info" \
        "$HOME/snap/spotify/common/.cache/spotify/Data" \
        "$HOME/.rustup/toolchains/"{stable-x,nightly-x,nightly-2024-01-01-x}
    mkdir -p "$log/dist-upgrade" "$CLEAN_ROOT/root/.local/share/Trash/files"
    touch "$log/dist-upgrade/state.tar.gz" "$log/log.192.168.1.23" "$CLEAN_ROOT/root/.local/share/Trash/files/f"
    touch "$log/syslog" "$log/syslog.1" "$log/syslog.2.gz" "$log/app/a.log.old" "$log/app/a b.log.12" \
        "$log/installer/initial-status.gz" "$log/journal/j.1" \
        "$HOME/.cache/app/deep/f" "$HOME/.cache/.hidden" "$HOME/keep" \
        "$HOME/.local/share/Trash/files/dir/f" "$HOME/.local/share/Trash/info/f" \
        "$HOME/snap/spotify/common/.cache/spotify/keep"
}

run() { env -u RUSTUP_HOME PATH="$T/bin" "$BASH" "$clean" "$@" > "$T/out" 2>&1; status=$?; }

# ---- A full run
setup; run
log="$CLEAN_ROOT/var/log"
check "exit 0 when every step works" [ "$status" = 0 ]
check "the commands' output is hidden" not said 'noise|npm warn'
purge=$(grep -E '^apt-get -y purge .*linux-' "$T/calls" | tr ' ' '\n' | grep linux- | LC_ALL=C sort | tr '\n' ' ')
check "only old kernels are purged: not the running, newest, held or meta ones" [ "$purge" = \
    "linux-headers-5.15.0-71 linux-headers-5.15.0-71-generic linux-hwe-5.15-headers-5.15.0-71 linux-image-5.15.0-60-generic linux-image-5.15.0-71-generic linux-lowlatency-hwe-5.15-headers-5.15.0-71 linux-modules-5.15.0-71-generic linux-modules-extra-5.15.0-71-generic " ]
check "the removed kernels are named" said '^Old kernels +5 MB +removed 5\.15\.0-60 5\.15\.0-71$'
check "orphans are purged" called '^apt-get -y purge liborphan1 liborphan2:i386$'
check "… and named" said 'removed 2: liborphan1 liborphan2:i386$'
check "the APT cache is cleared" called '^apt-get clean$'
check "rotated logs are gone" [ ! -e "$log/syslog.1" -a ! -e "$log/syslog.2.gz" -a ! -e "$log/app/a.log.old" -a ! -e "$log/app/a b.log.12" ]
check "live, installer and journal logs stay" [ -e "$log/syslog" -a -e "$log/installer/initial-status.gz" -a -e "$log/journal/j.1" ]
check "files that only look rotated stay" [ -e "$log/dist-upgrade/state.tar.gz" -a -e "$log/log.192.168.1.23" ]
check "the journal keeps 7 days" called '^journalctl --vacuum-time=7days$'
check "the trash is emptied, root's too" [ -z "$(find "$HOME/.local/share/Trash" "$CLEAN_ROOT/root/.local/share/Trash" -mindepth 2)" ]
check "… as the user it belongs to" called "^sudo -u $(stat -c %U "$HOME") find .*/home/me/.*-exec rm"
check "the cache is emptied, the rest of the home stays" [ -z "$(find "$HOME/.cache" -mindepth 1)" -a -e "$HOME/keep" ]
check "an old snap revision is removed" called '^snap remove core --revision=10$'
check "a snap that is only disabled stays" not called 'snap remove alone'
check "the Spotify cache is cleared, its other files stay" [ ! -e "$HOME/snap/spotify/common/.cache/spotify/Data" -a -e "$HOME/snap/spotify/common/.cache/spotify/keep" ]
check "only nightly toolchains are removed" [ "$(ls "$HOME/.rustup/toolchains")" = stable-x ]
check "the total is shown" said '^Freed 55 MB$'

# ---- Nothing left: the second run on the same tree
printf 'ii  linux-image-5.15.0-76-generic\n' > "$T/packages"
stub deborphan <<< ':'
stub snap <<< 'echo "No snaps are installed yet." >&2'
run
check "a second run finds nothing" [ "$status" = 0 -a "$(grep -c 'nothing to remove' "$T/out")" = 8 ]
check "a step that did nothing shows no space" said '^Trash +nothing to remove$'

# ---- The total is the net change, what other programs wrote included
setup
stub df <<'S'
n=$(( $(cat "$T/n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$T/n"
free=(0 100 120 105 105)   # MB: the first step frees 20, 15 are written in the second
printf 'Filesystem Avail\n/dev/a %s000000\n' "${free[$(( n < 4 ? n : 4 ))]}"
S
run
check "the total is the net change of the whole run" said '^Freed 5 MB$'
check "a separate /boot is measured" called '^df .* /boot '

# ---- Files that cannot be removed
setup; chmod a-w "$HOME/.cache/app/deep"; run; chmod u+w "$HOME/.cache/app/deep"
check "a cache entry that cannot be deleted is a failure" said '^User cache .*FAILED: .*Permission denied'
check "… and exits 1" [ "$status" = 1 ]
setup; rm "$T/bin/rm"; export real_rm=/bin/rm
stub rm <<'S'
# A program writes in the folder while it is deleted.
[[ "$*" == *"/me/.cache/"* ]] || exec "$real_rm" "$@"
echo "rm: cannot remove 'x': Directory not empty" >&2; exit 1
S
run
check "a cache entry in use is none" said '^User cache .*cleared, except [0-9]+ entries in use$'
check "… and exits 0" [ "$status" = 0 ]
setup; mkdir -p "$CLEAN_ROOT/home/a/.local/share/Trash/files/locked"; touch "$CLEAN_ROOT/home/a/.local/share/Trash/files/locked/f"
chmod a-w "$CLEAN_ROOT/home/a/.local/share/Trash/files/locked"; run; chmod u+w "$CLEAN_ROOT/home/a/.local/share/Trash/files/locked"
check "a trash that cannot be emptied is a failure" said '^Trash .*FAILED: '
check "… and the other users' are emptied" [ -z "$(find "$HOME/.local/share/Trash" -mindepth 2)" ]

setup; mkdir -p "$CLEAN_ROOT/home/a/.local/share/Trash/files"; chmod 000 "$HOME/.cache" "$CLEAN_ROOT/home/a/.local/share/Trash/files"
run; chmod 700 "$HOME/.cache" "$CLEAN_ROOT/home/a/.local/share/Trash/files"
check "a cache that cannot be read is a failure" said '^User cache .*FAILED: .*Permission denied'
check "a trash that cannot be read is a failure" said '^Trash .*FAILED: cannot read '

# ---- A folder of root's in /home that others can write to
setup; rm "$T/bin/stat"
stub stat <<< 'if [[ "${!#}" == */shared ]]; then echo root; else echo me; fi'
mkdir -p "$CLEAN_ROOT/home/shared/.local/share/Trash" "$T/target"; touch "$T/target/f"
ln -s "$T/target" "$CLEAN_ROOT/home/shared/.local/share/Trash/files"; run
check "root does not follow a link somebody left in /home" [ -e "$T/target/f" ]

# ---- A step that fails half-way
setup
stub snap <<'S'
if [[ "$1" == list ]]; then
    printf 'Name V Rev T P Notes\na 1 1 s x disabled\na 2 2 s x -\nb 1 3 s x disabled\nb 2 4 s x -\nc 1 5 s x disabled\nc 2 6 s x -\n'
elif [[ "$2" == b ]]; then echo "error: b is in use" >&2; exit 1
fi
S
run
check "what was removed before and after a failure is named" said '^Snap revisions .*removed a \(1\) c \(5\); FAILED: error: b is in use$'

# ---- Missing tools, and a failing one
setup; rm "$T/bin/"{snap,deborphan,rustup}; rm -r "$HOME/snap"; export NPM_STATUS=1; run; unset NPM_STATUS
check "missing tools are skipped" [ "$(grep -c 'skipped: .*not installed' "$T/out")" = 4 ]
check "a failure is shown with its reason and exits 1" said '^npm cache .*FAILED: npm broke$'
check "… and exits 1" [ "$status" = 1 ]

# ---- apt would go further than asked
for extra in 'Remv linux-generic [1]' 'Inst linux-image-unsigned-5.15.0-71-generic (1)'; do
    setup; export APT_EXTRA="$extra"; run; unset APT_EXTRA
    check "no purge when apt would also ${extra%% *} something" not called '^apt-get -y purge'
    check "… and the step fails" said '^Old kernels .*FAILED: nothing purged: apt would also'
done

# ---- Options and sudo
setup; run --verbose
check "--verbose shows the commands' output" said 'noise from apt'
check "… and the summary" said '^Freed '
setup; export NPM_STATUS=1; run -v; unset NPM_STATUS
check "a failure is seen with --verbose too" [ "$status" = 1 ]
setup; run --bogus
check "an unknown option does nothing and exits 2" [ "$status" = 2 -a ! -s "$T/calls" ]
setup; export SUDO_STATUS=1; run; unset SUDO_STATUS
check "without sudo nothing is cleaned" [ "$status" = 1 -a -e "$HOME/.cache/.hidden" ]

# ---- Removals that fail without a word
setup
stub snap <<'S'
[[ "$1" == list ]] || exit 1
printf 'Name V Rev T P Notes\na 1 1 s x disabled\na 2 2 s x -\n'
S
stub rustup <<< 'exit 1'
run
check "a silent snap failure is shown" said '^Snap revisions .*FAILED: could not remove a \(1\)$'
check "a silent rustup failure is shown" said '^Rust nightlies .*FAILED: could not remove nightly-x$'

exit "$failed"
