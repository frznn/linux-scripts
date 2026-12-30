#!/bin/bash
set -euo pipefail
#
# Regression test of code-open: what it starts for a link or a file, with VSCode
# installed as a package, as a snap, or not at all. Every program it could start is a stand-in that records its
# arguments, so nothing opens and no desktop setting changes.
#
# Usage: tests/code-open.sh [<code-open script to test>], which has to read
# CODE_OPEN_ROOT: an older one would start the real VSCode
# Prints one line per check; exits 1 if any fails.

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
code_open="$(realpath "${1:-$here/../utils/code-open.sh}")"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
failed=0

# --- stand-ins -----------------------------------------------------------------
# Each prints its path from the sandbox and its arguments, one call to a line.
stand_in() {  # <path> [<exit code>]
    mkdir -p "$(dirname "$1")"
    printf '#!/bin/bash\n{ printf "%%s" "${0#%s/}"; printf " <%%s>" "$@"; echo; } >> %q\nexit %d\n' \
        "$work_dir" "$work_dir/calls" "${2:-0}" > "$1"
    chmod +x "$1"
}
stand_in "$work_dir/package/usr/bin/code"
stand_in "$work_dir/package/usr/share/code/code"
stand_in "$work_dir/snap/snap/bin/code"
mkdir -p "$work_dir/none" "$work_dir/home/.local/bin"
for tool in notify-send xdg-mime update-desktop-database; do stand_in "$work_dir/bin/$tool"; done

# --- files ---------------------------------------------------------------------
proj="$work_dir/proj"
mkdir -p "$proj/.ai" "$proj/src"
touch "$proj/src/x.py"

# run <install> <argument…>: what code-open started, with the sandbox's path as @
run() {
    local root="$work_dir/$1"; shift
    rm -f "$work_dir/calls"
    env -u CODE_OPEN_ROOT -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_RUNTIME_DIR -u VSCODE_APPDATA \
        HOME="$work_dir/home" PATH="$work_dir/bin:/usr/bin:/bin" CODE_OPEN_ROOT="$root" \
        bash "$code_open" "$@" > "$work_dir/out" 2>&1 && status=0 || status=$?
    calls="$(sed "s|$work_dir|@|g" "$work_dir/calls" 2>/dev/null || true)"
}

check() {  # <description> <expected calls> [<expected exit code>]
    if [[ "$calls" == "$2" && "$status" == "${3:-0}" ]]; then
        printf "ok    %s\n" "$1"
    else
        printf "FAIL  %s\n      got:  %s (exit %s)\n      want: %s (exit %s)\n" "$1" "$calls" "$status" "$2" "${3:-0}"
        failed=1
    fi
}

# --- each install --------------------------------------------------------------
file="vscode://file$proj/src/x.py:3:7"
login="vscode://some.extension/callback?code=a%20b&state=c"

run package --url "$file"
check "package: a file link opens its project folder and the file at the position" \
    "package/usr/bin/code <@/proj> <-g> <@/proj/src/x.py:3:7>"
run package --url "$login"
check "package: any other link goes to VSCode as it is" "package/usr/share/code/code <--open-url> <$login>"
run package "$proj/src/x.py"
check "package: a file" "package/usr/bin/code <@/proj> <-g> <@/proj/src/x.py>"
run package "$proj/src"
check "package: a folder, alone" "package/usr/bin/code <@/proj/src>"

run snap --url "$file"
check "snap: a file link" "snap/snap/bin/code <--force-user-env> <@/proj> <-g> <@/proj/src/x.py:3:7>"
run snap --url "$login"
check "snap: any other link goes to VSCode as the snap's own handler hands it" \
    "snap/snap/bin/code <--force-user-env> <--open-url> <$login>"
run snap "$proj/src"
check "snap: a folder" "snap/snap/bin/code <--force-user-env> <@/proj/src>"

run none --url "$file"
check "no VSCode: a file link says so" \
    "bin/notify-send <code-open> <VSCode is not installed: neither /usr/bin/code nor /snap/bin/code is there>" 1
run none --url "$login"
check "no VSCode: any other link says so" \
    "bin/notify-send <code-open> <VSCode is not installed: neither /usr/bin/code nor /snap/bin/code is there>" 1

# --- the desktop entries ---------------------------------------------------------
mkdir -p "$work_dir/home/.config/code-open"
echo '# none' > "$work_dir/home/.config/code-open/extensions"
run snap --sync
check "--sync with no extension listed claims vscode: links alone" \
    "bin/update-desktop-database <@/home/.local/share/applications>
bin/xdg-mime <default> <vscode-url.desktop> <x-scheme-handler/vscode>"

exit "$failed"
