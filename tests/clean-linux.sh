#!/bin/bash
set -uo pipefail
#
# Regression test of clean-linux: each step deletes what it should and
# nothing else, and the summary says so.
#
# Nothing real can be touched: PATH holds only a folder with stand-ins for sudo,
# apt-get, snap and the like and links to the basic tools, so a command the
# script should not find fails instead of running; files are in a temporary tree.
#
# Usage: tests/clean-linux.sh [<clean-linux to test>]
# Prints one line per check; exits 1 if any fails.

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
clean="$(realpath "${1:-$here/../clean-linux}")"
work_dir="$(mktemp -d)"
holder=""
trap '[[ -z "$holder" ]] || kill "$holder"; rm -rf "$work_dir"' EXIT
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

# The data folder of a Chromium or Electron program, with caches and what must stay.
electron() {
    mkdir -p "$1/Cache/Cache_Data" "$1/Code Cache" "$1/Service Worker/CacheStorage" \
        "$1/Service Worker/Database" "$1/Local Storage" "$1/IndexedDB"
    touch "$1/Preferences" "$1/Cookies" "$1/Cache/Cache_Data/f"
}

# A fresh tree where every step has something to remove.
setup() {
    T=""; T=$(mktemp -d "$work_dir/case.XXXX"); export T
    # With an empty $T every stand-in's path below would be a real one.
    [[ -n "$work_dir" && "$T" == "$work_dir"/case.* && -d "$T" ]] ||
        { echo "no temporary folder: stopped" >&2; exit 1; }
    mkdir "$T/bin"; : > "$T/calls"
    local tool
    for tool in bash awk cat du env find grep head mktemp realpath rm sed sort stat sync tail tee test tr uniq wc sleep; do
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
    # With package names it is asked for their sizes: 1000 kB each.
    stub dpkg-query <<'S'
if (( $# > 3 )); then shift 3; for p in "$@"; do echo "ii  1000"; done; else cat "$T/packages"; fi
S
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
    stub npm <<< 'if [[ "$1" == config ]]; then [[ "$*" == *--logs-max=0* ]] || { mkdir -p "$HOME/.npm/_logs"; touch "$HOME/.npm/_logs/$$"; }; echo "${NPM_CACHE:-$HOME/.npm}"; exit; fi; echo "npm warn"; echo "npm broke" >&2; exit "${NPM_STATUS:-0}"'
    stub rustup <<< 'echo "noise from rustup"; rm -r "$HOME/.rustup/toolchains/$3"'
    # Flatpak: one app of each kind, one unused runtime in the system. The
    # listing must never be answered with yes.
    stub flatpak <<'S'
case "$*" in
    "ps "*) echo "${FLATPAK_RUNNING:-}" ;;
    "uninstall --unused --system")
        read -r answer; [[ "$answer" == n ]] || echo "DELETED" >> "$T/calls"
        printf '\n 1.\t   \torg.x.Platform\t25.08\tr\n 2.\t   \torg.x.Platform.GL.default\t25.08-extra\tr\n\nProceed? [Y/n]: n\n'; exit 1 ;;
    "uninstall --unused --user") echo "Nothing unused to uninstall" ;;
    "list "*) printf 'org.x.App\tstable\t900.0\xc2\xa0MB\norg.x.Platform\t25.08\t100.5\xc2\xa0MB\norg.x.Platform.GL.default\t25.08-extra\t2.0\xc2\xa0MB\n' ;;
esac
S
    stub go <<'S'
if [[ "$1" == env ]]; then echo "$HOME/go/pkg/mod"; else rm -rf "$HOME/go/pkg/mod"; fi
S
    stub podman <<'S'
case "$1" in
    info) echo "$HOME" ;;
    system) printf 'Images|%s (100%%)\nContainers|7GB (100%%)\n' "${PODMAN_SIZE:-1.5GB}" ;;
esac
S
    stub snap <<'S'
[[ "$1" == list ]] || { echo "noise from snap"; exit 0; }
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
        "$HOME/snap/spotify/common/.cache/spotify/Data" "$HOME/snap/spotify/common/keep" \
        "$HOME/.rustup/toolchains/"{stable-x,nightly-x,nightly-2024-01-01-x}
    mkdir -p "$log/dist-upgrade" "$CLEAN_ROOT/root/.local/share/Trash/files"
    touch "$log/dist-upgrade/state.tar.gz" "$log/log.192.168.1.23" "$CLEAN_ROOT/root/.local/share/Trash/files/f"
    touch "$log/syslog" "$log/syslog.1" "$log/syslog.2.gz" "$log/app/a.log.old" "$log/app/a b.log.12" \
        "$log/installer/initial-status.gz" "$log/journal/j.1" \
        "$HOME/.cache/app/deep/f" "$HOME/.cache/.hidden" "$HOME/keep" \
        "$HOME/.local/share/Trash/files/dir/f" "$HOME/.local/share/Trash/info/f" \
        "$HOME/snap/spotify/common/.cache/spotify/Data/f"
    # Programs of Chromium's family, as they lay out their folders.
    local c="$HOME/.config"
    electron "$c/Code"; mkdir -p "$c/Code/CachedExtensionVSIXs" "$c/Code/User/globalStorage/ext/Cache"
    electron "$c/Browsers/Brave/Profile 1"; mkdir -p "$c/Browsers/Brave/Profile 1/Extensions/abc/Cache"
    touch "$c/Browsers/Brave/Local State"; mkdir "$c/Browsers/Brave/ShaderCache"
    mkdir -p "$c/other/Cache"; touch "$c/other/Cache/precious"
    electron "$HOME/.var/app/org.x.App/config/App"; mkdir -p "$HOME/.var/app/org.x.App/cache/c" "$HOME/.var/app/org.x.App/data/Cache"
    electron "$HOME/snap/sig/7/.config/Signal"; ln -s 7 "$HOME/snap/sig/current"
    mkdir -p "$c/Code/WebStorage/12/"{CacheStorage,IndexedDB} "$HOME/.local/share/containers"
    electron "$HOME/snap/chromium/common/chromium/Default"
    mkdir -p "$HOME/.cargo/"{bin,registry/{src,cache,index}/idx,git/{checkouts,db}/repo} \
        "$HOME/go/pkg/mod/m" "$HOME/go/src" "$HOME/.gradle/"{caches,jdks,wrapper/dists} \
        "$HOME/.npm/_npx/0abc" "$HOME/.nvm/.cache/bin" "$HOME/.nvm/versions"
}

run() { env -u RUSTUP_HOME -u CARGO_HOME -u GRADLE_USER_HOME -u NVM_DIR PATH="$T/bin" "$BASH" "$clean" "$@" > "$T/out" 2>&1; status=$?; }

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
check "snaps' caches are cleared, their data stays" [ ! -e "$HOME/snap/spotify/common/.cache/spotify" -a -e "$HOME/snap/spotify/common/keep" ]
left=$(cd "$HOME" && find .config .var snap \( -name '*Cache*' -o -name cache \) -print | LC_ALL=C sort | tr '\n' ' ')
check "of the apps' folders only known caches go" [ "$left" = ".config/Browsers/Brave/Profile 1/Extensions/abc/Cache .config/Code/User/globalStorage/ext/Cache .config/other/Cache .var/app/org.x.App/cache .var/app/org.x.App/data/Cache " ]
check "settings, logins and site data stay" [ "$(find "$HOME/.config" "$HOME/.var" "$HOME/snap" \( -name Preferences -o -name Cookies -o -name IndexedDB -o -name Database -o -name 'Local Storage' \) ! -path '*/current/*' | wc -l)" = 26 ]
check "the summary counts the apps" said '^App caches .*cleared 3 apps$'
check "… and the snaps" said '^Snap caches .*cleared 3 snaps$'
check "unused runtimes are removed by name, as root" called '^sudo flatpak uninstall --system -y --noninteractive org\.x\.Platform//25\.08 org\.x\.Platform\.GL\.default//25\.08-extra$'
check "… which were listed without root" not called '^sudo flatpak uninstall --unused'
check "Cargo loses its unpacked sources only" [ "$(cd "$HOME/.cargo" && echo registry/*/* git/*/*)" = "registry/cache/idx registry/index/idx git/db/repo" ]
check "what must be downloaded again stays without --deep" [ -e "$HOME/go/pkg/mod/m" -a -e "$HOME/.gradle/caches" -a -e "$HOME/.npm/_npx/0abc" -a -e "$HOME/.nvm/.cache/bin" ]
check "… and no image is removed" not called '^podman image'
check "only nightly toolchains are removed" [ "$(ls "$HOME/.rustup/toolchains")" = stable-x ]
check "the total is shown" said '^Freed 70 MB$'

# ---- Nothing left: the second run on the same tree
printf 'ii  linux-image-5.15.0-76-generic\n' > "$T/packages"
stub deborphan <<< ':'
stub snap <<< 'echo "No snaps are installed yet." >&2'
stub flatpak <<< '[[ "$1" == ps ]] || echo "Nothing unused to uninstall"'
run
check "a second run finds nothing" [ "$status" = 0 -a "$(grep -c 'nothing to remove' "$T/out")" = 11 ]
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
[[ "$*" == *" $HOME/.cache/"* ]] || exec "$real_rm" "$@"
echo "rm: cannot remove 'x': Directory not empty" >&2; exit 1
S
run
check "a cache entry in use is none" said '^User cache .*cleared; [0-9]+ left behind'
check "… and exits 0" [ "$status" = 0 ]
setup; mkdir -p "$CLEAN_ROOT/home/a/.local/share/Trash/files/locked"; touch "$CLEAN_ROOT/home/a/.local/share/Trash/files/locked/f"
chmod a-w "$CLEAN_ROOT/home/a/.local/share/Trash/files/locked"; run; chmod u+w "$CLEAN_ROOT/home/a/.local/share/Trash/files/locked"
check "a trash that cannot be emptied is a failure" said '^Trash .*FAILED: '
check "… and the other users' are emptied" [ -z "$(find "$HOME/.local/share/Trash" -mindepth 2)" ]

setup; mkdir -p "$CLEAN_ROOT/home/a/.local/share/Trash/files"; chmod 000 "$HOME/.cache" "$CLEAN_ROOT/home/a/.local/share/Trash/files"
run; chmod 700 "$HOME/.cache" "$CLEAN_ROOT/home/a/.local/share/Trash/files"
check "a cache that cannot be read is a failure" said '^User cache .*FAILED: cannot read '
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
setup; rm "$T/bin/"{snap,deborphan,rustup,flatpak}; export NPM_STATUS=1; run; unset NPM_STATUS
check "missing tools are skipped" [ "$(grep -c 'skipped: .*not installed' "$T/out")" = 4 ]
check "a failure is shown with its reason and exits 1" said '^npm cache .*FAILED: npm broke$'
check "… and exits 1" [ "$status" = 1 ]

# ---- apt would go further than asked
for extra in 'Remv linux-generic [1]' 'Inst linux-image-unsigned-5.15.0-71-generic (1)'; do
    setup; export APT_EXTRA="$extra"; run; unset APT_EXTRA
    check "no purge when apt would also ${extra%% *} something" not called '^apt-get -y purge'
    check "… and the step fails" said '^Old kernels .*FAILED: nothing purged: apt would also'
done

# ---- Programs that run
hold() {  # <file>: keep it open until `release`
    sleep 60 3< "$1" & holder=$!
}
mention() {  # <argument>: run a program that was given it
    bash -c 'read -t 60 < <(sleep 60)' program "$1" & holder=$!
}
release() { kill "$holder"; wait "$holder" 2> /dev/null; holder=""; }
setup; hold "$HOME/.config/Browsers/Brave/Local State"; export FLATPAK_RUNNING=org.x.App; run; unset FLATPAK_RUNNING; release
check "a running browser keeps its caches" [ -e "$HOME/.config/Browsers/Brave/Profile 1/Cache/Cache_Data/f" ]
check "… and a running Flatpak app" [ -e "$HOME/.var/app/org.x.App/cache/c" -a -e "$HOME/.var/app/org.x.App/config/App/Cache" ]
check "… the others lose them" [ ! -e "$HOME/.config/Code/Cache" ]
check "… and the summary names the running ones" said '^App caches .*cleared 1 apps; in use: Browsers, org\.x\.App$'
setup; hold "$HOME/.cache/app/deep/f"; run; release
check "a folder of ~/.cache in use stays, the others go" [ -e "$HOME/.cache/app/deep/f" -a ! -e "$HOME/.cache/.hidden" ]
setup; hold "$HOME/snap/sig/7/.config/Signal/Cookies"; run; release
check "a running snap keeps its caches" [ -e "$HOME/snap/sig/7/.config/Signal/Cache" -a ! -e "$HOME/snap/chromium/common/chromium/Default/Cache" ]

setup; mention "--user-data-dir=$HOME/.config/Code"; run; release
check "a program given its folder as an argument runs" [ -e "$HOME/.config/Code/Cache" -a ! -e "$HOME/.config/Browsers/Brave/Profile 1/Cache" ]
for joined in "/usr/lib/x/x --type=gpu --user-data-dir=FOLDER --lang=en" "x --dir FOLDER --v"; do
    setup; mv "$HOME/.config/Code" "$HOME/.config/My Mail"; mention "${joined/FOLDER/"$HOME/.config/My Mail"}"; run; release
    check "… and one whose arguments are joined into one" [ -e "$HOME/.config/My Mail/Cache" ]
done
setup; mention "/usr/lib/x/x $HOME/.config/Code en"; run; release
check "… by spaces alone too" [ -e "$HOME/.config/Code/Cache" ]
setup; cp "$(PATH=/usr/bin:/bin type -P sleep)" "$HOME/.config/Code/Code"; "$HOME/.config/Code/Code" 60 & holder=$!
run; release
check "… and one started from its folder" [ -e "$HOME/.config/Code/Cache" ]
setup; (cd "$HOME/.config/Code" && exec sleep 60) & holder=$!
run; release
check "… and one that works in it" [ -e "$HOME/.config/Code/Cache" ]
setup; cp "$(ldd /bin/sleep | awk '/libc\.so/ { print $3 }')" "$HOME/.cache/app/libc.so.6"
LD_LIBRARY_PATH="$HOME/.cache/app" sleep 60 & holder=$!
run; release
check "… and one that only mapped a file" [ -e "$HOME/.cache/app/libc.so.6" ]
setup; mkdir "$HOME/.cache/Browsers" "$HOME/.mozilla" "$HOME/.cache/mozilla"; hold "$HOME/.config/Browsers/Brave/Local State"; run; release
check "a program that runs keeps its folder in ~/.cache too" [ -e "$HOME/.cache/Browsers" -a ! -e "$HOME/.cache/mozilla" ]
for tree in registry/src/idx git/checkouts/repo; do
    setup; touch "$HOME/.cargo/$tree/lib.rs"; mention "$HOME/.cargo/$tree/lib.rs"; run --deep; release
    check "a build that reads ${tree%%/*} stops both Cargo steps" [ "$(cd "$HOME/.cargo" && echo registry/{src,cache}/* git/*/*)" = "registry/src/idx registry/cache/idx git/checkouts/repo git/db/repo" ]
done
setup; mention "$HOME/go/pkg/mod/m/x.go"; run --deep; release
check "Go's modules stay while in use" [ -e "$HOME/go/pkg/mod/m" ]
setup; mention "$HOME/.gradle/caches/x.jar"; run --deep; release
check "Gradle's caches stay while in use" [ -e "$HOME/.gradle/caches" ]
setup; mkdir "$HOME/.npm/_npx/1def"; mention "$HOME/.npm/_npx/0abc/server.js"; run --deep; release
check "an npx package that runs stays, the others go" [ -e "$HOME/.npm/_npx/0abc" -a ! -e "$HOME/.npm/_npx/1def" ]
setup; rm -r "$HOME/.var/app/org.x.App/config"; chmod 000 "$HOME/.var/app/org.x.App/cache"; run; chmod 700 "$HOME/.var/app/org.x.App/cache"
check "an app's cache that cannot be read is a failure" said '^App caches .*FAILED: cannot read '

setup; mv "$HOME/.cargo" "$T/disk"; ln -s "$T/disk" "$HOME/.cargo"; touch "$T/disk/git/checkouts/repo/f"; hold "$HOME/.cargo/git/checkouts/repo/f"; run; release
check "a folder behind a link is recognised" [ -e "$T/disk/git/checkouts/repo/f" ]

# ---- --deep
setup; run --deep
check "--deep removes the downloads" [ ! -e "$HOME/go/pkg/mod" -a ! -e "$HOME/.cargo/registry/cache/idx" -a ! -e "$HOME/.cargo/git/db/repo" -a ! -e "$HOME/.gradle/caches" -a ! -e "$HOME/.gradle/wrapper/dists" -a ! -e "$HOME/.npm/_npx/0abc" -a ! -e "$HOME/.nvm/.cache/bin" ]
check "… and nothing beside them" [ -e "$HOME/go/src" -a -e "$HOME/.cargo/bin" -a -e "$HOME/.cargo/registry/index/idx" -a -e "$HOME/.gradle/jdks" -a -e "$HOME/.nvm/versions" ]
check "… and the unused images" called '^podman image prune --all --force$'
setup; export PODMAN_SIZE=0B; run --deep; unset PODMAN_SIZE
check "no prune without an unused image" not called '^podman image'

setup; rm -r "$HOME/.local/share/containers"; run --deep
check "podman is not started, and so set up, where it was never used" not called '^podman'
setup; mkdir -p "$T/npm/_npx/0abc"; export NPM_CACHE="$T/npm"; run --deep; unset NPM_CACHE
check "npm's configured folder is used" [ ! -e "$T/npm/_npx/0abc" ]

# ---- --dry-run
dd_file() { mkdir -p "${1%/*}"; head -c "$2" /dev/zero > "$1"; }
setup
dd_file "$CLEAN_ROOT/var/log/journal/id/system@1.journal" 3000000; touch -d '20 days ago' "$CLEAN_ROOT/var/log/journal/id/system@1.journal"
dd_file "$CLEAN_ROOT/var/log/journal/id/system@2.journal" 9000000
dd_file "$CLEAN_ROOT/var/cache/apt/pkgcache.bin" 4000000
dd_file "$CLEAN_ROOT/var/cache/apt/archives/a.deb" 2000000
(cd "$T/root" && find . -printf '%p %y %s %T@\n' | sort) > "$T/before"
run --dry-run --deep
check "--dry-run exits 0" [ "$status" = 0 ]
check "… changes no file" [ "$(cd "$T/root" && find . -printf '%p %y %s %T@\n' | sort)" = "$(cat "$T/before")" ]
check "… asks for no password" not called '^sudo'
check "… runs nothing that deletes" not called 'DELETED|^apt-get (-y|clean)|^snap remove|^npm cache|^rustup|^journalctl|^flatpak uninstall .*-y|^go clean|^podman image|^rm .*/root/'
check "… says what would go, with its size" said '^Old kernels +8 MB +would remove 5\.15\.0-60 5\.15\.0-71$'
check "… APT's index files included" said '^APT cache +6 MB +would clear$'
check "… and the journal's old archives only" said '^Journal +3 MB +would keep the last 7 days$'
check "… runtimes too" said '^Flatpak runtimes +102 MB +would remove 2: '
check "… and adds it up" said '^Would free about 1\.6 GB\. Nothing was deleted\.$'
check "… with no step left out" [ "$(grep -c 'would ' "$T/out")" = 19 ]
setup; export APT_EXTRA='Remv linux-generic [1]'; run -n; unset APT_EXTRA
check "a purge that would be refused shows in a dry run" said '^Old kernels .*FAILED: nothing purged'

setup; rm -r "$HOME/.local/share/Trash"; run -n
check "a dry run says that it did not look at other users' trash" said "^Trash .*yours is empty; other users' not checked"
setup; mv "$T/bin/flatpak" "$T/bin/flatpak.real"
stub flatpak <<< 'if [[ "$*" == *--unused*--user* ]]; then echo "error: broken"; exit 1; fi; exec "$T/bin/flatpak.real" "$@"'
run -n
check "a failing Flatpak listing shows in a dry run" said '^Flatpak runtimes .*would remove 2: .*FAILED: error: broken$'
check "… and exits 1" [ "$status" = 1 ]

# ---- Options and sudo
setup; run --verbose
check "--verbose shows the commands' output" said 'noise from apt'
check "… of snap and rustup too" [ "$(grep -cE '^noise from (snap|rustup)$' "$T/out")" = 3 ]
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
