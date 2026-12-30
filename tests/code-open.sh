#!/bin/bash
set -euo pipefail
#
# Regression test of code-open: what it starts for a link or a file, with VSCode
# installed as a package, as a snap, or not at all; and what goes to the item
# viewer instead. Every program it could start is a stand-in that records its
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
stand_in() {  # <path> [<how it ends, a command>]
    mkdir -p "$(dirname "$1")"
    printf '#!/bin/bash\n{ printf "%%s" "${0#%s/}"; printf " <%%s>" "$@"; echo; } >> %q\n%s\n' \
        "$work_dir" "$work_dir/calls" "${2:-exit 0}" > "$1"
    chmod +x "$1"
}
stand_in "$work_dir/package/usr/bin/code"
stand_in "$work_dir/package/usr/share/code/code"
stand_in "$work_dir/snap/snap/bin/code"
mkdir -p "$work_dir/none" "$work_dir/home/.local/bin"
for tool in notify-send xdg-mime update-desktop-database; do stand_in "$work_dir/bin/$tool"; done
viewer="$work_dir/home/.local/bin/ai-gui"

# --- files ---------------------------------------------------------------------
proj="$work_dir/proj"
mkdir -p "$proj/.ai" "$proj/notes/deep" "$proj/src"
touch "$proj/notes/tasks.md" "$proj/notes/deep/a b.md" "$proj/notes/run.sh" "$proj/src/x.py"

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

# --- the item viewer -----------------------------------------------------------
item="vscode://file$proj/notes/tasks.md:12"
editor="snap/snap/bin/code <--force-user-env> <@/proj> <-g> <@/proj/notes/tasks.md:12>"

run snap --url "$item"
check "no viewer: the link of an item opens in the editor" "$editor"
stand_in "$viewer" "echo shown"
run snap --url "$item"
check "the link of an item opens in the viewer" "home/.local/bin/ai-gui <item> <--tell> <@/proj/notes/tasks.md:12>"
run snap --url "vscode://file$proj/notes/deep/a%20b.md:3:9"
check "its column is left out, and its name decoded" "home/.local/bin/ai-gui <item> <--tell> <@/proj/notes/deep/a b.md:3>"
run snap --url "vscode://file$proj/notes/tasks.md"
check "a whole file too" "home/.local/bin/ai-gui <item> <--tell> <@/proj/notes/tasks.md>"
run none --url "$item"
check "the viewer needs no VSCode" "home/.local/bin/ai-gui <item> <--tell> <@/proj/notes/tasks.md:12>"
for other in "notes/run.sh" "notes/deep/" "notes/gone.md"; do
    run snap --url "vscode://file$proj/$other"
    check "not the viewer's to say: $other" "$(grep -v ai-gui <<< "$calls" || true)"
    [[ -n "$calls" ]] || { printf "FAIL  nothing opened for %s\n" "$other"; failed=1; }
done
run snap "$proj/notes/tasks.md"
check "a file opened by its path, not by a link, goes to the editor" \
    "snap/snap/bin/code <--force-user-env> <@/proj> <-g> <@/proj/notes/tasks.md>"

# What the viewer says and how it ends, and whether the editor then opens.
shut="home/.local/bin/ai-gui <item> <--tell> <@/proj/notes/tasks.md:12>"
while IFS='|' read -r what how then; do
    stand_in "$viewer" "$how"
    run snap --url "$item"
    [[ "$then" == shut ]] && check "$what: the editor stays shut" "$shut" || check "$what: the editor opens" "$shut"$'\n'"$editor"
done <<'END'
a viewer that refuses the file|echo "not mine" >&2; exit 1|open
an older viewer, without the verb|echo "unknown argument" >&2; exit 2|open
a viewer ended by a signal before its window|kill -TERM $$|open
one ended by a signal after it|echo shown; kill -TERM $$|shut
one that ends well and says nothing|exit 0|open
its button for the editor|echo shown; echo edit|open
END

# --- the desktop entries ---------------------------------------------------------
mkdir -p "$work_dir/home/.config/code-open"
echo '# none' > "$work_dir/home/.config/code-open/extensions"
run snap --sync
check "--sync with no extension listed claims vscode: links alone" \
    "bin/update-desktop-database <@/home/.local/share/applications>
bin/xdg-mime <default> <vscode-url.desktop> <x-scheme-handler/vscode>"

exit "$failed"
