# shellcheck shell=bash
# custom.example.sh — template for ~/.config/update-all/custom.sh, the list of
# everything update-all should check that no package manager offers.
#
#   mkdir -p ~/.config/update-all && cp custom.example.sh ~/.config/update-all/custom.sh
#
# An entry is two functions; adding the pair is all it takes. The name may hold
# dashes but no spaces.
#
#   <name>.check   prints ONE line when an update is pending, as "old → new";
#                  prints nothing when there is none. A non-zero return means the
#                  check itself failed, and the line, if any, is the reason.
#                  It must not prompt, install or hang: the daily timer runs it.
#   <name>.apply   installs the update; may prompt. Non-zero return: it failed.
#
# Both run in bash with `set -uo pipefail` (no -e). Anything else the file
# defines is a helper of yours. update-all provides:
#
#   newer <old> <new>   true when <new> is the higher version
#   find_bin <name>     path of a command, looking in ~/.local/bin as well
#   warn <text>         a warning line, for .apply
#   $NET_TIMEOUT        seconds to allow a lookup: timeout "$NET_TIMEOUT" curl …
#   $NPM                the npm in use (may be empty)
#   $SELF_DIR           the folder update-all is in
#
# Ask the source the INSTALLER uses for the latest version. A check that reads
# another one disagrees with it silently: a confident "up to date", or an update
# that installing never clears.

# A tool with an updater of its own: compare its version with the latest release.
#
# mytool.check() {
#   local bin have want
#   bin=$(find_bin mytool) || return 0          # not installed here: nothing to say
#   have=$("$bin" --version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
#   want=$(timeout "$NET_TIMEOUT" curl -fsSL https://api.github.com/repos/OWNER/mytool/releases/latest \
#     | jq -r '.tag_name // empty' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
#   [[ -n "$have" && -n "$want" ]] || { echo "installed or latest version unknown"; return 1; }
#   newer "$have" "$want" || return 0
#   echo "$have → $want"
# }
# mytool.apply() { mytool update; }

# Discord's .deb, through update-discord from this repository.
#
# discord.check() {
#   local out
#   dpkg-query -W discord >/dev/null 2>&1 || return 0
#   out=$(timeout "$NET_TIMEOUT" "$SELF_DIR/update-discord" --check --no-notify 2>/dev/null) || return 1
#   sed -nE 's/^Update available: (\S+) -> (\S+)$/\1 → \2/p' <<<"$out"
# }
# discord.apply() { "$SELF_DIR/update-discord"; }
