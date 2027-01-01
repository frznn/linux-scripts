# linux-scripts

Useful scripts for Linux.

## update-all

One report for every update source on this box: **APT**, **Flatpak** (user *and* system scope, apps and runtimes/extensions alike, all named), **global npm** packages, and your **custom installs**, everything none of those will ever offer, listed in [one file of yours](#custom-installs). Checking is read-only and needs no privileges; applying is always explicit.
Only a source with something to report is shown (pending updates, a failed check, or an unsupported
npm global); when there is none, the output is the closing "Everything is up to date." line.

Sources: `apt` · `flatpak` · `npm` · `custom`

```bash
update-all                  # check everything, show how to apply, then prompt
update-all npm custom       # only these sources (still prompts)
update-all --notify         # check + desktop notification; never prompts
update-all --full           # don't truncate long lists
update-all --cached         # replay the last check's results, however old (no re-check)
update-all --fresh          # ignore the cached results and check now
```

There is no `--apply` flag: a run reports what is pending, prints the command that applies each
source **by hand**, and then asks. The prompt takes `Y` (all, the default — plain Enter applies
everything), `n` (nothing), or a list of sources to apply — and appears only on a terminal, so an
unattended run reports and stops, which is what makes a "yes" default safe. A plain run reuses the
last check's results if they are under an hour old.

A lookup that gets no answer (network down, a tool erroring) is listed as `check failed` under its
source and is never counted as up to date.

Exit codes: `0` nothing pending (even if a check failed) or applied · `10` pending, not applied ·
`1` an apply failed — the closing lines name each one with its error.

### Pending reboot

On Debian-family systems an upgrade can leave `/var/run/reboot-required` behind (with the packages that asked in `/var/run/reboot-required.pkgs`). `update-all` then ends its run with `Reboot required — <packages>`, adds the same line to the `--notify` notification, and — when nothing is pending — sends a "Reboot required" notification of its own. Without the file it says nothing. `UPDATE_ALL_REBOOT_FILE` and `UPDATE_ALL_REBOOT_PKGS` override the two paths.

### Click-to-update notification

The `--notify` notification can be made clickable: a click opens a terminal running `update-all`
on the cached results, at the usual prompt. The terminal is never guessed — set it in
`~/.config/update-all/terminal` (the first line that is not blank or a `#` comment) or in
`$UPDATE_ALL_TERMINAL`, which wins. It must take the command to run as trailing arguments:

```bash
mkdir -p ~/.config/update-all
echo 'gnome-terminal --' > ~/.config/update-all/terminal   # or: cosmic-term --, terminator -x, konsole -e
```

With no terminal configured, or the configured one not installed, the notification has no click
action and ends `Run: update-all` instead of `Click this notification to update`.

### Install

```bash
ln -sfn "$PWD/update-all" ~/.local/bin/update-all
```

For a daily check + notification, a **user** systemd timer (no root — the check path is unprivileged):

```ini
# ~/.config/systemd/user/update-all.service
[Unit]
Description=Check for pending updates (apt, flatpak, npm, custom) and notify
[Service]
Type=oneshot
ExecStart=%h/.local/bin/update-all --notify
SuccessExitStatus=0 10          # exit 10 = "updates pending", not a failure
```
```ini
# ~/.config/systemd/user/update-all.timer
[Unit]
Description=Daily update check
[Timer]
OnCalendar=*-*-* 10:00:00
RandomizedDelaySec=30m
Persistent=true
Unit=update-all.service
[Install]
WantedBy=timers.target
```
```bash
systemctl --user daemon-reload && systemctl --user enable --now update-all.timer
```

### Custom installs

A `.deb` downloaded by hand, a release binary, a tool with its own updater: no package manager will ever report an update for these. List them in `~/.config/update-all/custom.sh` (or the file `$UPDATE_ALL_CUSTOM` names), a bash file with two functions per entry, as long as they need to be:

```bash
mytool.check() { … }                  # prints "old → new" when an update is pending, nothing when not
mytool.apply() { mytool update; }     # installs it
```

Start from the template, which holds the full contract, the helpers available and two worked entries:

```bash
mkdir -p ~/.config/update-all && cp custom.example.sh ~/.config/update-all/custom.sh
```

A check that returns non-zero is listed as `check failed`, with the line it printed as the reason; so is a file with a syntax error, or an entry missing one of its two functions. The daily timer runs the checks, so they must not prompt or hang. Without the file, the source has nothing to check.

Find `.deb`s that apt will never update, the usual candidates, with:

```bash
comm -23 <(dpkg-query -W -f='${Package}\n' | sort) \
         <(apt-cache dumpavail | awk '/^Package: /{print $2}' | sort -u)
```

### npm targets are engine-aware

`npm outdated` reports the registry's `latest` dist-tag regardless of whether your node can run it.
On node 20 that means `npm@12` (needs node ≥22), which npm then refuses with `EBADENGINE`, and
`corepack@0.35.0`, which installs with a mere warning and is then unsupported. So for each pending
package `update-all` resolves the newest published version whose `engines.node` your node actually
satisfies — using the `semver` that npm itself ships — and says why it held back:

```
npm  10.8.2 → 11.19.0   (latest 12.0.2 needs node ^22.22.2 || ^24.15.0 || >=26.0.0)
```

It also flags globals whose *installed* version already violates its engines. Those are not
"outdated" — the compatible release is older — so nothing else would ever report them.

npm itself is resolved via `~/.nvm/alias/default` with its own `bin/` prepended to `PATH`. Without
that, a systemd unit's bare `PATH` picks the distro `npm`/`node` and the check reports "up to date"
with an empty `/usr` prefix — a silent false negative.

## update-discord

Keeps Discord current: it is installed from a downloaded `.deb` with no apt repo, so nothing else
will ever offer an update. `--check` reports without installing; `--no-notify` additionally
suppresses the desktop notification, for callers that report for themselves (`update-all`).

## clean-linux

Frees disk space on an Ubuntu-family desktop: old kernels, orphaned packages, logs, trash, and the caches of the system, the desktop apps and the development tools. It hides the commands' output and ends with a summary of what each step removed and the space it freed.

```bash
clean-linux --dry-run   # show what would go and how big it is; delete nothing
clean-linux             # clean
clean-linux --deep      # also remove what has to be downloaded again when needed
clean-linux --verbose   # show the commands' output as they run
```

**It asks for no confirmation**, so start with `--dry-run`. Run it as your own user: it asks for the sudo password itself. Close your browsers and apps first, since the caches of a running program are left alone.

```
Old kernels       412 MB  removed 5.15.0-71
Orphan packages           nothing to remove
User cache        1.2 GB  cleared; in use: google-chrome
App caches        2.5 GB  cleared 11 apps; in use: google-chrome
Snap revisions            skipped: snap not installed
npm cache         155 MB  cleared

Freed 4.3 GB
```

### What it removes

| Step | Removed | Kept |
|---|---|---|
| Old kernels | every other kernel, with its headers and modules | the running one, the newest of each flavour, any held one, the metapackages |
| Orphan packages | the libraries `deborphan` lists, purged | |
| APT cache | downloaded packages, and index files APT makes again | |
| Rotated logs | `.gz`, `.old` and numbered files in `/var/log` | live logs, and the records in `installer` and `dist-upgrade` |
| Journal | archived entries older than 7 days | |
| Trash | every user's, root's included | |
| User cache | everything in `~/.cache` | folders in use |
| App caches | caches of Chromium browsers and Electron apps in `~/.config`, and of Flatpak apps | logins, history, settings, extensions, site data; running apps |
| Snap caches | the same, and each snap's `.cache` | as above; running snaps |
| Snap revisions | old revisions | the active one, and snaps you disabled |
| Flatpak runtimes | the ones none of your apps uses | pinned ones |
| npm cache | all of it | |
| Cargo sources | unpacked crates and git checkouts | the downloads they are unpacked from |
| Rust nightlies | every nightly toolchain | the other toolchains |

`--deep` adds:

| Step | Removed |
|---|---|
| Go modules | the module cache (`GOMODCACHE`) |
| Cargo downloads | crate archives and git repositories |
| Gradle | `caches` and the downloaded Gradle versions |
| npx and nvm | packages `npx` fetched, and nvm's downloads |
| Podman images | **every** image no container uses, the ones you built included |

### What it costs afterwards

Apps start a little slower once, and the first build of a Rust project unpacks its sources again. What npm and other tools had kept in their caches (`~/.cache` holds those of pip and Go's builds, for two) is fetched or built again when needed. A web app that works offline has to be opened online once. After `--deep`, the next build needs the network, and an image you built has to be built again.

### Good to know

- A program counts as running when one of your processes has something open in its folder, was started from it or was given it as an argument.
- A step whose tool is not installed is skipped. One that fails does not stop the others: its line says `FAILED` and why, after what it had removed by then.
- A purge that would make APT touch any package other than the listed ones is refused.
- `N left behind` in a cache step means that a program wrote to N of the folders while they were deleted, or that something is mounted there.
- The space freed is the change in free disk space over the whole run, so another program writing meanwhile shows in it. `--dry-run` adds up sizes instead; it runs without sudo, so it leaves out what only root can read, as other users' trash, and what it says of the journal is an estimate.
- Exit codes: `0` done · `1` a step failed, or no sudo · `2` wrong usage.

### Install

```bash
ln -sfn "$PWD/clean-linux" ~/.local/bin/clean-linux
```

It needs bash and the basic tools every Ubuntu has; `deborphan` is optional (`sudo apt install deborphan`). `tests/clean-linux.sh` tests it in a temporary folder, with stand-ins for `sudo` and the package managers.

## link-picker

Per-click browser/profile chooser for opening links. Registers as the default web browser, then prompts for a browser and one of its profiles via `yad`. Each profile list ends with **Guest** (Chromium-family browsers) or **Private** (Firefox-family); when a Firefox-family browser is already running, its list offers **Running window** and **Private**.

The browser starts in the picker's working directory, which it inherits from whatever opened the link. If that directory has been deleted (an editor started from a worktree that has since been removed, say), the picker first changes to `$HOME`, or `/` if that fails: a Chromium-family browser cannot hand a URL to its running instance from a deleted directory, and aborts without opening a tab. A directory that still exists is left as it is.

### Dependencies

- `yad` (GTK dialog)
- `jq` (parsing a Chromium-family browser's `Local State`)
- `xrandr` (centering the dialog on the primary monitor)
- the browsers themselves, listed in the browsers file below

### Browsers

The browsers come from `~/.config/link-picker/browsers` (`$XDG_CONFIG_HOME` is honoured), one per line, exactly four fields separated by `|`; blank lines and lines starting with `#` are ignored, and a comment cannot follow a browser on its line:

```
# name   | family   | profile folder                                   | command
Brave    | chromium | ~/.config/BraveSoftware/Brave-Browser            | brave-browser
Chromium | chromium | ~/.var/app/org.chromium.Chromium/config/chromium | flatpak run org.chromium.Chromium
Firefox  | firefox  | ~/.mozilla/firefox                               | firefox
```

- **family** — `chromium` reads profiles from `<folder>/Local State` and opens one with `--profile-directory`, Guest with `--guest`; `firefox` reads `<folder>/profiles.ini` and opens one with `-P`, Private with `--private-window`.
- With a Chromium-family browser, a link opens in a new window when the last window used in that profile is an installed app (a PWA window), even though the profile's normal window is open. The running browser chooses the window and a launch option cannot override it; using the profile's normal window once before clicking the link avoids it.
- **command** — split into words, never run through a shell; a leading `~/` is expanded in the folder only.
- A browser whose command is not installed is left out, so one file can serve several machines. For a flatpak that means the app itself: the command must read `flatpak run [option …] <app id>`, where each option is one of `flatpak run`'s own and an option that takes a value uses the `=` form with a value (`--branch=stable`, not `--branch stable`); any other flatpak form is a malformed line. `--user` (or `-u`), `--system`, `--installation=`, `--arch=` and `--branch=` select which installed copy must be present.
- Private opens each URL in a private window of its own, since `--private-window` takes a single URL.
- A malformed line is reported with its line number and nothing opens.

Without the file the built-in list is Firefox and Chrome (`google-chrome`, `~/.config/google-chrome`); the file replaces that list, so it also sets the order.

### Install

1. Place the script somewhere on `PATH` and make it executable:
   ```bash
   install -Dm755 link-picker ~/.local/bin/link-picker
   ```

2. Create a desktop entry at `~/.local/share/applications/link-picker.desktop`:
   ```ini
   [Desktop Entry]
   Version=1.0
   Type=Application
   Name=Link picker
   Comment=Choose browser and profile per click
   Exec=/home/USER/.local/bin/link-picker %U
   Terminal=false
   MimeType=x-scheme-handler/http;x-scheme-handler/https;
   NoDisplay=false
   Icon=web-browser
   ```
   Replace `USER` with your username (or use `$HOME` expanded at install time).

3. Refresh the desktop database and set it as the http(s) handler:
   ```bash
   update-desktop-database ~/.local/share/applications/
   xdg-mime default link-picker.desktop x-scheme-handler/http x-scheme-handler/https
   ```
   Do not use `xdg-settings set default-web-browser`: it also makes the entry the default for `text/html`, `x-scheme-handler/about` and `x-scheme-handler/unknown`, whatever its `MimeType` declares, which is exactly what the next section warns against. Desktops take the http handler as the default browser, so `xdg-mime` is enough. If you ran it already, delete the `text/html=link-picker.desktop`, `x-scheme-handler/about=link-picker.desktop` and `x-scheme-handler/unknown=link-picker.desktop` lines from `~/.config/mimeapps.list`.

4. Verify:
   ```bash
   xdg-mime query default x-scheme-handler/http
   xdg-mime query default x-scheme-handler/https
   ```

### Important: keep `MimeType` narrow

Only register for `x-scheme-handler/http` and `x-scheme-handler/https`. Do **not** add:

- `text/html` / `application/xhtml+xml` — would intercept any HTML file opened by any app (`text/html` is an opt-in, below, for those who want that)
- `x-scheme-handler/about` — browsers' internal `about:` URLs (Electron apps use these too)
- `x-scheme-handler/unknown` — the catch-all fallback for unknown URL schemes; intercepts updater/IPC URLs from Electron apps (e.g. Discord), causing stuck popups and unwanted browser launches on file downloads

### Optional: open local HTML files through the picker

If you want local `.html` files to get the browser and profile choice too, add `text/html;` to the entry's `MimeType` (`MimeType=text/html;x-scheme-handler/http;x-scheme-handler/https;`) and make it the default for that type:

```bash
update-desktop-database ~/.local/share/applications/
xdg-mime default link-picker.desktop text/html
```

The cost: every HTML file that any application opens goes through the picker first, including a file manager's double-click, a mail attachment, a saved report or documentation opened with `xdg-open`, so each one asks before it opens. To undo it, remove `text/html;` from `MimeType` and set `text/html` back to your browser's entry with `xdg-mime default <browser>.desktop text/html`. `about` and `unknown` have no such opt-in.

## code-open

Opens files in VSCode together with their project folder (the nearest ancestor holding a `.ai`, else the file's directory), so a terminal or AI session started there gets that folder as cwd. A directory opens as a window of its own folder. `code-open --url vscode://file/<path>:line:col` does the same for a link (other `vscode://` URLs pass to VSCode's own handler). A link to a Markdown file shows just the item at the line, rendered, where the `ai-gui` viewer is installed and takes the file (`ai-gui item`). `code-open --sync` makes it the default app for a user-editable set of extensions and for `vscode://` links, so a chat link opens in a new window unless one already has that folder open.

### Install

```bash
ln -s ~/dev/frznn/linux-scripts/utils/code-open.sh ~/.local/bin/code-open
code-open --sync
```

The first sync writes `~/.config/code-open/extensions` (one extension per line, no dot, `#` comments) with common code and Markdown extensions, then generates `~/.local/share/applications/vscode-scope.desktop` and sets the defaults. Edit the list and run `code-open --sync` again to apply it; an extension removed from the list is released. A list with none left claims the `vscode://` links alone.

VSCode is the distribution package or, where that is missing, the snap.

Associations are per MIME type, so an extension is resolved through the system MIME database. One that resolves to `text/plain` or to a video, audio or image type is skipped with a warning, since claiming it would capture every plain-text file or a media class.

While the VSCode instance that would receive the request (the process listening on the CLI's IPC socket) is a build that a package upgrade has replaced, opening refuses with a notification to restart VSCode: such an instance still accepts the request but opens an empty window.
