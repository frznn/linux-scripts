#!/usr/bin/env bash
# code-open — open files in VSCode together with their project folder, and keep
# the desktop's file associations for a user-editable set of extensions.
#
#   code-open FILE...   open each file in the window of its project folder: the
#                       nearest ancestor holding a `.ai` (a context scope), else
#                       the enclosing git repository, else the file's own directory.
#                       A directory opens as a window of its own folder
#   code-open --url URL open a vscode://file/<path>[:line[:col]] link the same way
#                       (what a chat link click runs), or show just the item at the
#                       line, where the item viewer (`ai-gui item`) is installed and
#                       takes the file. Any other vscode:// URL is passed to VSCode's
#                       own handler
#   code-open --sync    make VSCode the default app for the extensions listed in
#                       ~/.config/code-open/extensions (one per line, no dot,
#                       `#` comments); writes the config with defaults if absent
#
# Associations are per MIME type, so --sync resolves each extension through the
# system MIME database; an extension that would capture a whole media class or
# every plain-text file is skipped with a warning.
#
# VSCode is the distribution package or, where that is missing, the snap.
#
# Opening refuses, with a notification, while the running VSCode is a build a
# package upgrade has replaced: such an instance answers with an empty window.

CONF=${XDG_CONFIG_HOME:-$HOME/.config}/code-open/extensions
APPS=${XDG_DATA_HOME:-$HOME/.local/share}/applications
ENTRY=vscode-scope.desktop
URL_ENTRY=vscode-url.desktop
MIMEAPPS=${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list
ROOT=${CODE_OPEN_ROOT:-}        # a stand-in for / where VSCode is looked for, for the tests
CODE_BIN=$ROOT/usr/share/code/code   # the package's Electron binary, which every VSCode process runs
CODE_PKG=$ROOT/usr/share/code/resources/app/package.json   # holds the installed version
DEFAULT_EXTS='md markdown sh bash zsh py js mjs ts tsx jsx json yaml yml toml rs go c h cpp hpp java rb php lua sql css scss'

# find_code — set CODE, the command that opens files and folders, and CODE_URL, the
# one a vscode:// link is handed to: each as the install's own desktop entries run
# it. The snap's differ from the package's: one command, with --force-user-env.
find_code() {
  local msg
  if [[ -x $ROOT/usr/bin/code ]]; then
    CODE=("$ROOT/usr/bin/code") CODE_URL=("$CODE_BIN" --open-url)
  elif [[ -x $ROOT/snap/bin/code ]]; then
    CODE=("$ROOT/snap/bin/code" --force-user-env) CODE_URL=("$ROOT/snap/bin/code" --force-user-env --open-url)
  else
    msg="VSCode is not installed: neither /usr/bin/code nor /snap/bin/code is there"
    echo "code-open: $msg" >&2
    command -v notify-send >/dev/null && notify-send 'code-open' "$msg"
    exit 1
  fi
}

scope_of() {
  local dir=$1
  while [[ $dir != / && $dir != $HOME ]]; do
    [[ -e $dir/.ai ]] && { printf '%s\n' "$dir"; return; }
    dir=$(dirname -- "$dir")
  done
  # No scope: a tree with no `.ai` of its own (the framework deployment) is still
  # a project, so prefer its git root over the file's folder.
  local top
  top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) && [[ -n $top ]] && { printf '%s\n' "$top"; return; }
  printf '%s\n' "$1"
}

# refuse_stale_instance — stop before handing off to a VSCode that a package
# upgrade replaced while it ran. Its main process keeps serving the IPC socket
# (the socket name carries only the first four characters of the version, so a
# 1.146 instance answers a 1.147 CLI), accepts the request, and opens a window
# with no folder and no file, saying nothing. A replaced binary shows in
# /proc/<pid>/exe with a " (deleted)" suffix; only a restart of VSCode cures it.
#
# Only the process that will receive the request counts, so the check asks which
# process listens on the socket the CLI is about to dial, rather than judging
# every running `code`. VSCode names that socket (ipc.net.ts):
#   $XDG_RUNTIME_DIR/vscode-<sha256(user-data dir)[0:8]>-<version[0:4]>-main.sock
# or, with no XDG_RUNTIME_DIR, <user-data dir>/<version[0:4]>-main.sock; the
# user-data dir is resolved from this process's environment as the CLI resolves
# it (userDataPath.ts: path.resolve, which keeps symlinks, hence realpath -s).
# Anything it cannot establish lets the open go ahead.
refuse_stale_instance() {
  local data ver sock pid msg
  [[ -n ${VSCODE_PORTABLE:-} ]] && return     # portable: socket lives elsewhere
  command -v ss >/dev/null || return
  data=$(realpath -ms -- "${VSCODE_APPDATA:-${XDG_CONFIG_HOME:-$HOME/.config}}/Code")
  ver=$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' "$CODE_PKG" 2>/dev/null | head -n1)
  [[ -n $ver ]] || return
  if [[ -n ${XDG_RUNTIME_DIR:-} ]]; then
    sock=$XDG_RUNTIME_DIR/vscode-$(printf '%s' "$data" | sha256sum | cut -c1-8)-${ver:0:4}-main.sock
  else
    sock=$data/${ver:0:4}-main.sock
  fi
  [[ -S $sock ]] || return                     # no instance: the CLI starts one
  # the listener's pid, from `users:(("code",pid=N,fd=M))`; the socket path is
  # matched as a whole field so a longer name sharing the prefix cannot match
  pid=$(ss -xlpH 2>/dev/null | awk -v s="$sock" '$5 == s { if (match($0, /pid=[0-9]+/)) print substr($0, RSTART + 4, RLENGTH - 4); exit }')
  [[ -n $pid && $(readlink "/proc/$pid/exe" 2>/dev/null) == "$CODE_BIN (deleted)" ]] || return
  msg="VSCode was upgraded while running (pid $pid runs the replaced build); quit and restart it, then open the link again"
  echo "code-open: $msg" >&2
  command -v notify-send >/dev/null && notify-send -i vscode 'code-open' "$msg"
  exit 1
}

# open_target PATH [:LINE[:COL]] — open a file in its project folder's window, and
# a directory as the window's own folder. A directory must be the only folder on
# the command line: given a second one, even after -g, VSCode builds an untitled
# workspace of both, and restores it at later starts if it was in the last window
# closed. A position means nothing for a directory and is dropped.
open_target() {
  if [[ -d $1 ]]; then
    "${CODE[@]}" "$1"
  else
    "${CODE[@]}" "$(scope_of "$(dirname -- "$1")")" -g "$1${2:-}"
  fi
}

open_files() {
  local f
  find_code
  refuse_stale_instance
  for f in "$@"; do
    # -s: keep symlinks unresolved, since a scope's `.ai` is itself a link into the state
    f=$(realpath -s -- "$f") || continue
    open_target "$f"
  done
}

# show_item PATH [:LINE[:COL]] — show a Markdown file in the item viewer, until its
# window is closed; false where the editor is to open the file instead. The viewer
# says `shown` once it has drawn the text, and `edit` after it for its button that
# asks for the editor. So `shown` alone is the one answer that leaves the editor shut:
# a file it does not take, a crash and an older viewer all say something else.
show_item() {
  local viewer line=${2#:}
  [[ ${1,,} == *.md && -f $1 ]] || return 1
  viewer=$(command -v ai-gui) || viewer=$HOME/.local/bin/ai-gui     # a desktop's PATH may lack it
  [[ -x $viewer ]] || return 1
  [[ $("$viewer" item --tell "$1${line:+:${line%%:*}}" 2>/dev/null) == shown ]]
}

# open_url URL — vscode://file/<path>[:line[:col]] opens like open_files with the
# position kept; every other vscode:// URL (auth callbacks, extension installs)
# goes to the stock handler untouched.
open_url() {
  local url=$1 rest path pos=
  if [[ $url != vscode://file/* ]]; then
    find_code
    exec "${CODE_URL[@]}" "$url"
  fi
  rest=${url#vscode://file}
  rest=${rest%%[?#]*}
  rest=$(printf '%b' "${rest//%/\\x}")        # URL-decode
  # the longer form first: the path's `.*` would take the line of it
  if [[ $rest =~ ^(.*[^/]):([0-9]+:[0-9]+)$ || $rest =~ ^(.*[^/]):([0-9]+)$ ]]; then
    path=${BASH_REMATCH[1]} pos=:${BASH_REMATCH[2]}
  else
    path=$rest
  fi
  path=$(realpath -s -- "$path") || exit 1
  ! show_item "$path" "$pos" || return 0
  find_code
  refuse_stale_instance
  open_target "$path" "$pos"
}

sync_associations() {
  local tmp ext mime mimes=()
  if [[ ! -f $CONF ]]; then
    mkdir -p "$(dirname "$CONF")"
    { echo '# Extensions VSCode opens by default (one per line, no dot); run `code-open --sync` after editing.'
      printf '%s\n' $DEFAULT_EXTS; } > "$CONF"
    echo "wrote $CONF"
  fi
  tmp=$(mktemp -d) || return 1
  while read -r ext; do
    ext=${ext%%#*}; ext=${ext//[[:space:]]/}; ext=${ext#.}
    [[ -n $ext ]] || continue
    : > "$tmp/x.$ext"
    mime=$(xdg-mime query filetype "$tmp/x.$ext")
    case $mime in
      ''|text/plain|video/*|audio/*|image/*)
        echo "skipped .$ext: resolves to '${mime:-nothing}', too broad to claim" >&2; continue ;;
    esac
    [[ " ${mimes[*]} " == *" $mime "* ]] || mimes+=("$mime")
  done < "$CONF"
  rm -r "$tmp"

  mkdir -p "$APPS"
  cat > "$APPS/$ENTRY" <<EOT
[Desktop Entry]
Name=VS Code (file + folder)
Comment=Open a file in VSCode together with its project folder
Exec=$HOME/.local/bin/code-open %F
Icon=vscode
Type=Application
Terminal=false
Categories=Utility;TextEditor;Development;
MimeType=$(IFS=';'; echo "${mimes[*]};")
NoDisplay=true
EOT
  cat > "$APPS/$URL_ENTRY" <<EOT
[Desktop Entry]
Name=VS Code (links, file + folder)
Comment=Open vscode://file links in the window of the file's project folder
Exec=$HOME/.local/bin/code-open --url %u
Icon=vscode
Type=Application
Terminal=false
StartupNotify=true
Categories=Utility;TextEditor;Development;
MimeType=x-scheme-handler/vscode;
NoDisplay=true
EOT
  # drop defaults from an earlier sync so a removed extension is released
  [[ -f $MIMEAPPS ]] && sed -i "/^[^=]*=$ENTRY;\?\$/d" "$MIMEAPPS"
  update-desktop-database "$APPS"
  (( ${#mimes[@]} )) && xdg-mime default "$ENTRY" "${mimes[@]}"
  xdg-mime default "$URL_ENTRY" x-scheme-handler/vscode
  echo "VSCode is the default for: ${mimes[*]}"
}

case $1 in
  --sync) sync_associations ;;
  --url)  open_url "$2" ;;
  *)      open_files "$@" ;;
esac
