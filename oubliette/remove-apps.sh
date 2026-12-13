#!/bin/bash
# remove-apps.sh — KASM Ubuntu Oubliette: build-time software removal and offline
# package-fetcher configuration, with verification.
#
# Usage (Dockerfile, as root, AFTER the agents and the model are installed and
# BEFORE mesa-sandbox-lockdown.sh):
#
#   RUN --mount=type=bind,source=remove-apps.sh,target=/tmp/remove-apps.sh \
#       --mount=type=bind,source=offline,target=/tmp/oubliette-offline \
#       /tmp/remove-apps.sh <user|agent>
#
# The offline/ files are read from $OUBLIETTE_OFFLINE_DIR (default
# /tmp/oubliette-offline, else the offline/ directory beside this script).
#
# What it does, in order:
#   1. prints an inventory of what it found (packages, paths, sizes);
#   2. removes each item with the method that fits it: dpkg packages are purged
#      one at a time and only when installed, files are deleted by literal path,
#      desktop configuration is edited in place;
#   3. installs the offline configuration for pip, npm, conda, Go, RubyGems, git;
#   4. verifies as uid 1000 (removed commands absent from a literal PATH, no
#      launcher left pointing at a removed program, the desktop, Xvnc and the
#      Data Store tools still present and runnable, each fetcher reporting its
#      offline setting) and exits non-zero listing EVERY problem it found.
#
# This is a deny-list over a general-purpose desktop image. It removes the easy
# routes (a browser, a sync client, curl) and nothing more: Python, Node, Perl
# and bash can still open sockets. See offline/README-offline.md.
#
# Files deleted from packages that stay installed (xwd, the git http helpers)
# would come back with `apt-get install --reinstall`; that needs root, which
# the lockdown that follows takes away.
set -euo pipefail

variant="${1:-}"
case "$variant" in
    user|agent) ;;
    *) echo "usage: remove-apps.sh <user|agent>" >&2; exit 2 ;;
esac
if [ "$(id -u)" != 0 ]; then echo "remove-apps.sh: must run as root (image build step)" >&2; exit 2; fi
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C        # apt's simulation output is parsed; sort and comm must agree

home=/home/kasm-user
uid=1000
self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
offline_dir="${OUBLIETTE_OFFLINE_DIR:-/tmp/oubliette-offline}"
[ -d "$offline_dir" ] || offline_dir="$self_dir/offline"
if [ ! -r "$offline_dir/pip.conf" ]; then
    echo "remove-apps.sh: offline/ files not found (looked in ${OUBLIETTE_OFFLINE_DIR:-/tmp/oubliette-offline} and $self_dir/offline)" >&2
    exit 2
fi

# Every directory a MESA image has ever put on PATH, as a literal: the checks
# must not depend on the PATH this build step happens to run with.
CHECK_PATH="$home/.local/bin:$home/.npm-global/bin:$home/.opencode/bin:$home/bin:$home/go/bin"
CHECK_PATH="$CHECK_PATH:/opt/oubliette/bin:/opt/oubliette/agents/bin:/opt/conda/bin:/opt/conda/condabin"
CHECK_PATH="$CHECK_PATH:/usr/local/go/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
CHECK_PATH="$CHECK_PATH:/usr/games:/usr/local/games:/snap/bin"

problems=()
problem() { problems+=("$1"); echo "  PROBLEM: $1" >&2; }
section() { printf '\n== %s\n' "$1"; }
# The image sets HOME=/home/kasm-user for root as well. Nothing this script
# runs may leave files there (gpg, npm and conda all write to $HOME, and a
# root-owned file in the home breaks the session), so root gets a scratch HOME
# and the uid-1000 checks get another, seeded with the dotfiles the fetchers
# read from the real home.
work=$(mktemp -d /tmp/remove-apps.XXXXXX)
trap 'rm -rf "$work"' EXIT
log="$work/log"
export HOME="$work/root-home"
check_home="$work/user-home"
mkdir -p "$HOME" "$check_home"
chmod 755 "$work"      # uid 1000 must reach its scratch home

# Run a command as the session user with a clean environment and the literal PATH.
as_user() { setpriv --reuid "$uid" --regid "$uid" --clear-groups env -i HOME="$check_home" PATH="$CHECK_PATH" LANG=C.UTF-8 "$@"; }
# Refresh the scratch home from the real one. A ~/.npmrc is always present in
# it, with the prefix line the base image writes, so the npm check proves the
# registry setting holds beside a user npmrc.
seed_check_home() {
    local f
    rm -rf "$check_home"; mkdir -p "$check_home/.config"
    for f in .npmrc .condarc .mambarc .gitconfig .gemrc .config/pip .config/go .config/git; do
        if [ -e "$home/$f" ]; then cp -a "$home/$f" "$check_home/$f"; fi
    done
    [ -e "$check_home/.npmrc" ] || printf 'prefix=%s/.npm-global\n' "$home" > "$check_home/.npmrc"
    chown -R "$uid:$uid" "$check_home"
}
seed_check_home

# `dpkg-query -W` also succeeds for a package dpkg merely knows about ("un") or
# whose config files are left ("rc"), so the status field is what is tested.
pkg_status()    { dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null; }
pkg_installed() { [ "$(pkg_status "$1")" = installed ]; }
pkg_count()     { dpkg-query -W -f='${db:Status-Status}\n' | grep -c '^installed$'; }
pkg_kib()       { dpkg-query -W -f='${db:Status-Status} ${Installed-Size}\n' | awk '$1=="installed"{s+=$2} END{print s+0}'; }

# What a purge of the given packages would take with it, one name per line.
sim_removals() { apt-get -s -q purge "$@" 2>/dev/null | awk '$1=="Purg" || $1=="Remv" {print $2}' | sort -u; }
sim_autoremove() { apt-get -s -q autoremove --purge 2>/dev/null | awk '$1=="Purg" || $1=="Remv" {print $2}' | sort -u; }

# ---------------------------------------------------------------------------
# The lists
# ---------------------------------------------------------------------------

# dpkg packages, both variants. Names that are not installed are skipped, so
# extra names cost nothing and cover drift in the Kasm base.
pkgs=(
    # browsers, mail, chat, meetings, sync and remote-desktop clients
    google-chrome-stable chromium chromium-browser firefox thunderbird slack-desktop zoom
    signal-desktop nextcloud-desktop nextcloud-desktop-cmd
    remmina remmina-plugin-rdp remmina-plugin-secret remmina-plugin-vnc remmina-plugin-spice
    remmina-plugin-exec remmina-plugin-www remmina-plugin-x2go remmina-plugin-kwallet remmina-common
    # editors and office suites with their own network, extension and sync features
    code sublime-text onlyoffice-desktopeditors
    # GIMP (File > Create > Screenshot, Open Location), VLC (screen:// capture,
    # stream output), ffmpeg (x11grab + network output; only the audio service used it)
    gimp vlc ffmpeg
    # transfer and remote-execution tools
    ansible ansible-core gh gcm s3fs socat curl wget openssh-client
    # GVFS network backends: sftp://, ftp://, smb://, dav://, google-drive:// in
    # Thunar and `gio copy` (found by inspection; same class as the sync clients)
    gvfs-backends
    # screenshot and screen-recording tools (none is in the 1.17.0 base today)
    xfce4-screenshooter scrot gnome-screenshot imagemagick imagemagick-6.q16 graphicsmagick
    kazam simplescreenrecorder obs-studio maim flameshot shutter peek recordmydesktop
    gtk-recordmydesktop vokoscreen-ng spectacle ksnip
)

# Packages apt may remove together with one of the above. Anything else that a
# purge would drag along stops that purge and is reported.
#   ttf-mscorefonts-installer: Depends on wget (it downloads the fonts at install
#   time); its postrm deletes /usr/share/fonts/truetype/msttcorefonts. The
#   desktop does not use those fonts.
collateral_ok=(ttf-mscorefonts-installer)

# Automatically installed packages that become "no longer needed" once the
# apps are gone but are worth having on an analysis desktop: fonts (documents
# and plots render with them), xdg-utils (xdg-open/xdg-mime for local files)
# and zstd. They are marked manually installed before the sweep, which also
# keeps what they depend on.
keep_names=(xdg-utils zstd)
keep_regex='^fonts-'

# Packages that must never be swept up as "no longer needed".
protected=(
    xfce4-session xfce4-panel xfce4-settings xfce4-terminal xfwm4 xfdesktop4 thunar
    kasmvncserver python3 python3-yaml git zenity xdotool dbus-x11 openssl ca-certificates
    libcurl4t64 libcurl3t64-gnutls libcap2-bin snoopy
)

# vncconfig is the client of Xvnc's VNC extension: `vncconfig -set` changes
# server parameters at run time. It stays. What it can change is decided by
# Xvnc's -AllowOverride, not by this binary (with AllowOverride=AcceptPointerEvents
# `-set AcceptCutText=...`, `-set DLP_ClipSendMax=...` and `-set AllowOverride=...`
# all fail, checked on KasmVNC 1.3.4), any X client can send the same request,
# and test-oubliette.sh uses vncconfig to prove the clipboard cannot be turned
# back on. Set to 1 to delete it anyway (that test then reports SKIP).
remove_vncconfig=0

# Commands that must not resolve on the literal PATH for uid 1000 afterwards.
gone_cmds=(
    google-chrome google-chrome-stable google-chrome-orig chrome chromium chromium-browser
    x-www-browser gnome-www-browser www-browser
    firefox thunderbird slack zoom signal-desktop nextcloud nextcloudcmd remmina
    code subl sublime_text onlyoffice-desktopeditors desktopeditors
    Telegram telegram telegram-desktop
    gimp gimp-console vlc cvlc nvlc rvlc qvlc svlc ffmpeg ffplay ffprobe
    ansible ansible-playbook ansible-galaxy ansible-pull gh git-credential-manager
    s3fs socat curl wget ssh scp sftp ssh-keygen ssh-agent ssh-add ssh-keyscan ssh-copy-id
    aws aws_completer osn-mount.sh mesa-init.sh aiverde-setup irods-mcp-server
    xwd xwud xfce4-screenshooter scrot gnome-screenshot import kazam simplescreenrecorder obs
    maim flameshot shutter peek recordmydesktop
    GET HEAD POST lwp-request lwp-download lwp-dump lwp-mirror corepack squid
)

# Paths deleted in both variants.
paths=(
    # Telegram is the one app the Kasm base installs from a tarball
    /opt/Telegram /usr/share/applications/telegram.desktop
    # Kasm's Chrome wrappers and policy directory survive the package purge
    # (x-www-browser is a copy of Chrome's launcher, not an alternatives link)
    /usr/bin/google-chrome /usr/bin/google-chrome-orig /usr/bin/chrome /etc/opt/chrome /opt/google
    /usr/bin/x-www-browser /usr/bin/gnome-www-browser
    # directories the vendor packages leave behind
    /opt/Signal /opt/zoom /opt/sublime_text /opt/onlyoffice
    /usr/lib/firefox-addons
    # AWS CLI v2 (installed from the vendor zip by latest/Dockerfile)
    /usr/local/aws-cli /usr/local/bin/aws /usr/local/bin/aws_completer
    # OSN / s3fs: the mount helper, the mount root, and mesa-init.sh, whose
    # body is the s3fs mount pass (the Oubliette startup does not source it)
    /usr/local/bin/osn-mount.sh /usr/local/bin/mesa-init.sh /osn
    # AI Verde (hosted LLM) setup and the iRODS MCP server
    /usr/local/bin/aiverde-setup /usr/local/bin/irods-mcp-server
    # git transports that use libcurl: the http/https/ftp/ftps remote helpers,
    # the dumb-http fetch and DAV push commands, and IMAP send
    /usr/lib/git-core/git-remote-http /usr/lib/git-core/git-remote-https
    /usr/lib/git-core/git-remote-ftp /usr/lib/git-core/git-remote-ftps
    /usr/lib/git-core/git-http-fetch /usr/lib/git-core/git-http-push /usr/lib/git-core/git-imap-send
    # X11 screen dump tools. The x11-apps package stays: purging it takes the
    # xorg metapackage with it, and then much of X becomes "no longer needed".
    /usr/bin/xwd /usr/bin/xwud /usr/share/man/man1/xwd.1.gz /usr/share/man/man1/xwud.1.gz
    # libwww-perl's command-line HTTP clients (the Perl modules stay: xdg-utils
    # and others load them)
    /usr/bin/GET /usr/bin/HEAD /usr/bin/POST /usr/bin/lwp-request /usr/bin/lwp-download
    /usr/bin/lwp-dump /usr/bin/lwp-mirror
    # corepack downloads yarn/pnpm from the network and ignores npmrc
    /usr/local/bin/corepack /usr/local/lib/node_modules/corepack
    # Kasm's bundled Squid (web filtering for the browsers that are gone)
    /usr/local/squid /etc/squid
    # Kasm helper services (audio in/out, gamepad, printer relay, session
    # recorder, upload server, webcam) and the download relay directory
    /dockerstartup/audio_input /dockerstartup/gamepad /dockerstartup/jsmpeg /dockerstartup/printer
    /dockerstartup/recorder /dockerstartup/upload_server /dockerstartup/webcam /dockerstartup/kasmrx
    # Kasm profile scripts the Oubliette startup does not use. emblems.sh also
    # has an autostart entry. trustdesktop.sh stays (it only marks the user's
    # own ~/Desktop launchers as trusted).
    /dockerstartup/emblems.sh /etc/xdg/autostart/emblems.desktop
    /dockerstartup/generate_container_user /dockerstartup/kasm_default_profile.sh
    /dockerstartup/kasm_post_run_root.sh /dockerstartup/kasm_post_run_user.sh
    /dockerstartup/kasm_pre_shutdown_root.sh /dockerstartup/kasm_pre_shutdown_user.sh
    /dockerstartup/maximize_window.sh /dockerstartup/set_user_permission.sh /dockerstartup/custom_startup.sh
    # Kasm's default profile: world-writable, used only by kasm_default_profile.sh
    # (never run in MESA images). It holds launchers for every removed app, a
    # Firefox profile, an NSS database and a panel layout with those launchers.
    /home/kasm-default-profile
    # "Web Browser" and "Mail Reader" launchers (exo-open has nothing to start)
    /usr/share/applications/xfce4-web-browser.desktop /usr/share/applications/xfce4-mail-reader.desktop
    # apt sources, keys and pins of the removed vendors
    /etc/apt/sources.list.d/github-cli.list /usr/share/keyrings/githubcli-archive-keyring.gpg
    /etc/apt/sources.list.d/google-chrome.sources /etc/apt/sources.list.d/google-chrome.list
    /usr/share/keyrings/google-chrome.gpg /etc/default/google-chrome
    /etc/apt/sources.list.d/vscode.sources /etc/apt/sources.list.d/vscode.list /usr/share/keyrings/microsoft.gpg
    /etc/apt/sources.list.d/mozillateam-ubuntu-ppa-noble.sources /etc/apt/preferences.d/mozilla-firefox
    /etc/apt/sources.list.d/nextcloud-devs-ubuntu-client-noble.sources
    /etc/apt/sources.list.d/signal-xenial.list /etc/apt/sources.list.d/sublime-text.list
    # leftovers in the image home
    "$home/.wget-hsts" "$home/.ssh" "$home/.aws" "$home/.config/google-chrome" "$home/.mozilla"
    "$home/.config/aiverde" "$home/.claude-code-router" "$home/.gemini" "$home/.cache/antigravity"
    "$home/.local/bin/agy" "$home/.antigravity"
)

if [ "$remove_vncconfig" = 1 ]; then
    gone_cmds+=(vncconfig kasmvncconfig)
    paths+=(/usr/bin/kasmvncconfig /usr/bin/vncconfig /etc/alternatives/vncconfig)
fi

# Both variants: the DuckDB CLI reads and writes http(s):// and s3:// (it
# fetches its httpfs extension on first use), and mesa-ducklake starts it
# against a hosted catalogue. /opt/mesa itself stays: cyverse-login needs
# /opt/mesa/bin/python3 with python-irodsclient.
gone_cmds+=(duckdb mesa-ducklake mesa-mcp)
paths+=(
    /usr/local/bin/duckdb
    /usr/local/bin/mesa-ducklake /opt/mesa/bin/mesa-ducklake
    /usr/local/bin/mesa-mcp /opt/mesa/bin/mesa-mcp
)

case "$variant" in
user)
    # No agent CLIs, MCP servers or model runtime in the user variant.
    gone_cmds+=(claude codex ccr opencode agy mcp-server-filesystem
                ollama ollama-setup mesa-ollama-start)
    paths+=(
        "$home/.npm-global" "$home/.opencode" "$home/.npm" "$home/.npmrc"
        "$home/.claude.json" "$home/.claude" "$home/.codex" "$home/.config/opencode"
        "$home/.local/share/opencode" "$home/.local/state/opencode" "$home/.cache/opencode"
    )
    ;;
agent)
    # claude, codex, opencode and mcp-server-filesystem were moved to
    # /opt/oubliette/agents by install-agents.sh; that prefix is not touched.
    gone_cmds+=(agy ccr ollama-setup)
    paths+=(
        /usr/local/bin/ollama-setup
        "$home/.npm-global/bin/ccr" "$home/.npm-global/lib/node_modules/@musistudio"
    )
    ;;
esac

# ---------------------------------------------------------------------------
# 1. Inventory
# ---------------------------------------------------------------------------
started=$SECONDS
section "inventory ($variant variant)"
count_before=$(pkg_count); kib_before=$(pkg_kib)
echo "dpkg packages installed: $count_before ($((kib_before / 1024)) MiB by Installed-Size)"

echo "packages on the removal list that are installed:"
found_pkgs=()
for p in "${pkgs[@]}"; do
    if pkg_installed "$p"; then
        found_pkgs+=("$p")
        dpkg-query -W -f='  ${Package} ${Version} (${Installed-Size} KiB)\n' "$p"
    fi
done
echo "  -> ${#found_pkgs[@]} of ${#pkgs[@]} names"

echo "paths on the removal list that exist:"
found_paths=0
for f in "${paths[@]}"; do
    if [ -e "$f" ] || [ -L "$f" ]; then
        found_paths=$((found_paths + 1))
        printf '  %s (%s)\n' "$f" "$(du -sh -- "$f" 2>/dev/null | cut -f1)"
    fi
done
echo "  -> $found_paths of ${#paths[@]} paths"

echo "removal-list commands on PATH for uid $uid:"
as_user /bin/bash -c 'for c in "$@"; do p=$(type -P -- "$c") && printf "  %s -> %s\n" "$c" "$p"; done; exit 0' _ "${gone_cmds[@]}"

# State to compare against after the removal.
desktop_dirs=(/usr/share/applications /etc/xdg/autostart "$home/Desktop")
# Prints "file: program" for every Exec=/TryExec= whose program does not exist.
broken_desktop_entries() {
    local d f line prog
    for d in "${desktop_dirs[@]}"; do
        [ -d "$d" ] || continue
        for f in "$d"/*.desktop; do
            [ -f "$f" ] || continue
            while IFS= read -r line; do
                prog=${line#*=}; prog=${prog#\"}; prog=${prog%% *}; prog=${prog%\"}
                [ -n "$prog" ] || continue
                case "$prog" in
                    /*) [ -x "$prog" ] || echo "$f: $prog" ;;
                    *)  PATH="$CHECK_PATH" type -P -- "$prog" >/dev/null || echo "$f: $prog" ;;
                esac
            done < <(grep -E '^(Try)?Exec=' "$f")
        done
    done
    return 0
}
broken_before=$(broken_desktop_entries | sort -u)
auto_before=$(sim_autoremove)
had_oubliette=0
if [ -d /opt/oubliette ]; then had_oubliette=1; fi
# agent variant: the relocated agent launchers must still resolve afterwards
agents_before=""
if [ "$variant" = agent ]; then
    agents_before=$(as_user /bin/bash -c 'for c in claude codex opencode mcp-server-filesystem; do type -P "$c" >/dev/null && echo "$c"; done; exit 0')
fi

# ---------------------------------------------------------------------------
# 2a. dpkg packages: one at a time, only when installed, never past the list
# ---------------------------------------------------------------------------
section "purging packages"
declare -A allowed=()
for p in "${pkgs[@]}" "${collateral_ok[@]}"; do allowed[$p]=1; done

for p in "${pkgs[@]}"; do
    case "$(pkg_status "$p")" in
        installed) ;;
        config-files)   # removed earlier without purge: drop the leftover conffiles
            if dpkg --purge "$p" >"$log" 2>&1; then echo "  purged leftover config of $p"
            else problem "dpkg --purge $p failed: $(tail -n 2 "$log" | tr '\n' ' ')"; fi
            continue ;;
        *) continue ;;
    esac
    if ! sim=$(sim_removals "$p"); then problem "apt simulation failed for $p"; continue; fi
    extra=()
    while IFS= read -r r; do
        [ -n "$r" ] || continue
        [ -n "${allowed[$r]:-}" ] || extra+=("$r")
    done <<<"$sim"
    if [ "${#extra[@]}" -gt 0 ]; then
        problem "purging $p would also remove ${extra[*]}, which is not on the list; $p left in place"
        continue
    fi
    if apt-get -y -q purge "$p" >"$log" 2>&1; then
        with=$(printf '%s\n' "$sim" | awk -v p="$p" '$0 != p' | tr '\n' ' ')
        echo "  purged $p${with:+ (and with it: ${with% })}"
    else
        problem "apt-get purge $p failed: $(tail -n 3 "$log" | tr '\n' ' ')"
    fi
done

# Automatically installed dependencies that only the purged packages needed.
# Packages that were already unneeded in the base are left alone, so this step
# removes exactly what the purges above orphaned.
section "purging dependencies nothing else needs"
new_orphans() { comm -13 <(printf '%s\n' "$auto_before") <(sim_autoremove) | sed '/^$/d'; }
mapfile -t orphans < <(new_orphans)
keepers=()
for o in "${orphans[@]}"; do
    if [[ "$o" =~ $keep_regex ]]; then keepers+=("$o"); continue; fi
    for k in "${keep_names[@]}"; do
        if [ "$o" = "$k" ]; then keepers+=("$o"); fi
    done
done
if [ "${#keepers[@]}" -gt 0 ]; then
    if apt-mark manual "${keepers[@]}" >"$log" 2>&1; then
        echo "  kept (marked manually installed): ${keepers[*]}"
        mapfile -t orphans < <(new_orphans)
    else
        problem "apt-mark manual failed: $(tail -n 2 "$log" | tr '\n' ' ')"
    fi
fi
if [ "${#orphans[@]}" -eq 0 ]; then
    echo "  none"
else
    blocked=()
    for o in "${orphans[@]}"; do
        for k in "${protected[@]}"; do
            if [ "$o" = "$k" ]; then blocked+=("$o"); fi
        done
    done
    sim=$(sim_removals "${orphans[@]}") || sim="(apt simulation failed)"
    unexpected=$(comm -23 <(printf '%s\n' "$sim") <(printf '%s\n' "${orphans[@]}" | sort -u) | tr '\n' ' ')
    if [ "${#blocked[@]}" -gt 0 ]; then
        problem "apt calls these protected packages unneeded after the purge: ${blocked[*]}; no dependencies removed"
    elif [ -n "$unexpected" ]; then
        problem "purging the orphaned dependencies would also remove: $unexpected; no dependencies removed"
    elif apt-get -y -q purge "${orphans[@]}" >"$log" 2>&1; then
        echo "  purged ${#orphans[@]}: ${orphans[*]}"
    else
        problem "apt-get purge of the orphaned dependencies failed: $(tail -n 3 "$log" | tr '\n' ' ')"
    fi
fi
apt-get clean
rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# 2b. files
# ---------------------------------------------------------------------------
section "deleting files"
if command -v update-alternatives >/dev/null 2>&1; then
    # the alternatives database would otherwise keep pointing at deleted files
    alts=(google-chrome x-www-browser gnome-www-browser)
    if [ "$remove_vncconfig" = 1 ]; then alts+=(vncconfig); fi
    for alt in "${alts[@]}"; do
        if update-alternatives --query "$alt" >/dev/null 2>&1; then
            update-alternatives --remove-all "$alt" >/dev/null 2>&1 || problem "update-alternatives --remove-all $alt failed"
        fi
    done
fi
for f in "${paths[@]}"; do
    if [ -e "$f" ] || [ -L "$f" ]; then
        if rm -rf -- "$f"; then echo "  deleted $f"; else problem "could not delete $f"; fi
    fi
done
# launchers for the removed apps that were copied to the image home's desktop
if [ -d "$home/Desktop" ]; then
    for f in "$home/Desktop"/*.desktop; do
        [ -f "$f" ] || continue
        if grep -qiE '^Exec=.*(chrome|firefox|thunderbird|slack|zoom|signal|telegram|nextcloud|remmina|code|subl|onlyoffice|desktopeditors|gimp|vlc)' "$f"; then
            rm -f -- "$f"; echo "  deleted $f"
        fi
    done
fi

# Legacy apt keyring: in the Kasm base it holds only the Sublime HQ and Signal
# keys (the Ubuntu keys live in trusted.gpg.d). Deleted only if that is still so.
if [ -f /etc/apt/trusted.gpg ]; then
    if command -v gpg >/dev/null 2>&1; then
        other=$(gpg --homedir "$HOME" --batch --no-default-keyring --show-keys --with-colons /etc/apt/trusted.gpg 2>/dev/null \
                | awk -F: '$1=="uid" && $10 !~ /Sublime HQ|Open Whisper Systems|Signal/ {print $10}')
        if [ -z "$other" ]; then
            rm -f /etc/apt/trusted.gpg /etc/apt/trusted.gpg~; echo "  deleted /etc/apt/trusted.gpg (Sublime HQ and Signal keys only)"
        else
            echo "  NOTE: /etc/apt/trusted.gpg kept, it holds other keys: $(printf '%s' "$other" | tr '\n' ';')"
        fi
    else
        echo "  NOTE: /etc/apt/trusted.gpg kept (no gpg to inspect it)"
    fi
fi
leftover_sources=$(find /etc/apt/sources.list.d -maxdepth 1 -type f ! -name 'ubuntu.sources' ! -name 'cuda-*' 2>/dev/null | tr '\n' ' ')
[ -z "$leftover_sources" ] || echo "  NOTE: other apt sources remain: $leftover_sources"

# ---------------------------------------------------------------------------
# 2c. configuration that names what was removed
# ---------------------------------------------------------------------------
section "editing desktop configuration"

# s3fs needed allow_other for non-root users; latest/Dockerfile appended this line
if [ -f /etc/fuse.conf ] && grep -qx 'user_allow_other' /etc/fuse.conf; then
    sed -i '/^user_allow_other$/d' /etc/fuse.conf; echo "  /etc/fuse.conf: user_allow_other removed"
fi

# XFCE reads these system defaults: the image home has no ~/.config/xfce4.
# PrintScreen, Alt+PrintScreen and Shift+PrintScreen run xfce4-screenshooter;
# the WWW, HomePage and Mail keys run the removed browser and mail helpers.
kbd=/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml
if [ -f "$kbd" ]; then
    kbd_re='<property name="[^"]*" type="string" value="(xfce4-screenshooter[^"]*|exo-open --launch (WebBrowser|MailReader))"/>'
    if grep -qE "$kbd_re" "$kbd"; then
        n=$(grep -cE "$kbd_re" "$kbd")
        sed -i -E "\\#$kbd_re#d" "$kbd"
        echo "  $kbd: $n shortcut(s) removed"
    else
        echo "  $kbd: no screenshot, browser or mail shortcut"
    fi
fi

# Panel: drop the launcher(s) for the removed helpers and their ids. (The file
# is the image's own root-owned XML, so the standard-library parser is enough.)
panel=/etc/xdg/xfce4/panel/default.xml
if [ -f "$panel" ]; then
    /usr/bin/python3 -I - "$panel" xfce4-web-browser.desktop xfce4-mail-reader.desktop <<'PY' || problem "could not edit $panel"
import sys
import xml.etree.ElementTree as ET

path, bad = sys.argv[1], set(sys.argv[2:])
tree = ET.parse(path)
root = tree.getroot()
parent = {child: p for p in root.iter() for child in p}
drop = [p for p in root.iter("property")
        if p.get("value") == "launcher" and any(v.get("value") in bad for v in p.iter("value"))]
ids = {p.get("name").split("-", 1)[1] for p in drop}
for p in drop:
    parent[p].remove(p)
for p in root.iter("property"):
    if p.get("name") == "plugin-ids":
        for v in list(p):
            if v.get("value") in ids:
                p.remove(v)
if drop:
    tree.write(path, encoding="UTF-8", xml_declaration=True)
print("  %s: %d launcher(s) removed (plugin ids: %s)" % (path, len(drop), " ".join(sorted(ids)) or "none"))
PY
fi

# Preferred applications: no web browser or mail reader to prefer
helpers=/etc/xdg/xfce4/helpers.rc
if [ -f "$helpers" ] && grep -qE '^(WebBrowser|MailReader)=' "$helpers"; then
    sed -i -E '/^(WebBrowser|MailReader)=/d' "$helpers"; echo "  $helpers: WebBrowser and MailReader removed"
fi

if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database -q /usr/share/applications || problem "update-desktop-database failed"
fi

# ---------------------------------------------------------------------------
# 3. offline package fetchers (deterrence: each has a user-level override)
# ---------------------------------------------------------------------------
section "offline package-fetcher configuration"

# pip, system and every venv: the "global" level of pip's configuration
install -o root -g root -m 644 "$offline_dir/pip.conf" /etc/pip.conf
echo "  pip: /etc/pip.conf"

# npm: Node is the nodejs.org tarball under /usr/local, so the "builtin" level
# is <npm package dir>/npmrc. /etc/npmrc is never read here, and the "global"
# level follows the prefix, which the base points into the home.
npm_dir=""
if command -v npm >/dev/null 2>&1; then
    npm_dir=$(dirname "$(dirname "$(readlink -f "$(command -v npm)")")")
    if [ -f "$npm_dir/package.json" ]; then
        install -o root -g root -m 644 "$offline_dir/npmrc" "$npm_dir/npmrc"
        echo "  npm: $npm_dir/npmrc"
        # The tarball's files belong to uid 1001 (kasm-recorder in this image).
        # Make the directories on the way to that file, and npm itself, root's.
        # (The 125 MB node binary and the headers keep their owner: changing it
        # would copy them into this layer for no gain, no process runs as 1001.)
        find /usr/local -xdev -type d ! -uid 0 -exec chown root:root {} +
        find "$npm_dir" /usr/local/bin -xdev ! -uid 0 ! -path /usr/local/bin/node -exec chown -h root:root {} +
    else
        problem "npm found but its package directory was not ($npm_dir)"
    fi
else
    echo "  npm: not installed"
fi

# conda/mamba (the :gpu base has a user-owned /opt/conda)
if [ -x /opt/conda/bin/conda ]; then
    install -d -o root -g root -m 755 /etc/conda
    install -o root -g root -m 644 "$offline_dir/condarc" /etc/conda/.condarc
    echo "  conda: /etc/conda/.condarc"
else
    echo "  conda: not installed"
fi

# Go: $GOROOT/go.env holds the defaults `go env` starts from
if [ -x /usr/local/go/bin/go ]; then
    install -o root -g root -m 644 "$offline_dir/go.env" /usr/local/go/go.env
    echo "  go: /usr/local/go/go.env"
else
    echo "  go: not installed"
fi

# RubyGems (ruby is in the base for lolcat)
if command -v gem >/dev/null 2>&1; then
    install -o root -g root -m 644 "$offline_dir/gemrc" /etc/gemrc
    echo "  gem: /etc/gemrc"
fi

# git: only local repositories. The http(s)/ftp helpers are deleted above and
# ssh is gone; this closes git://, the one network transport built into git.
install -o root -g root -m 644 "$offline_dir/gitconfig" /etc/gitconfig
echo "  git: /etc/gitconfig"

if command -v R >/dev/null 2>&1 || command -v Rscript >/dev/null 2>&1; then
    problem "R is installed and has no offline configuration (add an Rprofile.site with an empty repos option)"
fi

# ---------------------------------------------------------------------------
# 4. Verification
# ---------------------------------------------------------------------------
section "verifying"
seed_check_home

# 4a. nothing on the list is left
for p in "${pkgs[@]}"; do
    if pkg_installed "$p"; then problem "package still installed: $p"; fi
done
for f in "${paths[@]}"; do
    if [ -e "$f" ] || [ -L "$f" ]; then problem "path still present: $f"; fi
done
left=$(as_user /bin/bash -c 'for c in "$@"; do p=$(type -P -- "$c") && printf "%s (%s)\n" "$c" "$p"; done; exit 0' _ "${gone_cmds[@]}")
if [ -n "$left" ]; then
    while IFS= read -r l; do problem "command still on PATH for uid $uid: $l"; done <<<"$left"
fi
if [ -f /etc/fuse.conf ] && grep -qx 'user_allow_other' /etc/fuse.conf; then problem "/etc/fuse.conf still has user_allow_other"; fi
for f in "$kbd" "$panel" "$helpers"; do
    [ -f "$f" ] || continue
    if grep -qE 'xfce4-screenshooter|WebBrowser|MailReader|xfce4-web-browser|xfce4-mail-reader' "$f"; then
        problem "$f still names a removed helper: $(grep -oE 'xfce4-screenshooter|WebBrowser|MailReader|xfce4-web-browser|xfce4-mail-reader' "$f" | sort -u | tr '\n' ' ')"
    fi
done
for f in "$kbd" "$panel"; do
    [ -f "$f" ] || continue
    /usr/bin/python3 -I -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$f" 2>/dev/null \
        || problem "$f is no longer well-formed XML"
done

# 4b. launchers: none that this script broke; ones broken in the base are listed
broken_after=$(broken_desktop_entries | sort -u)
new_broken=$(comm -13 <(printf '%s\n' "$broken_before") <(printf '%s\n' "$broken_after") | sed '/^$/d')
if [ -n "$new_broken" ]; then
    while IFS= read -r l; do problem "launcher points at a missing program: $l"; done <<<"$new_broken"
fi
old_broken=$(comm -12 <(printf '%s\n' "$broken_before") <(printf '%s\n' "$broken_after") | sed '/^$/d')
if [ -n "$old_broken" ]; then
    echo "  NOTE: launchers that were already broken in the base image (not touched):"
    printf '%s\n' "$old_broken" | sed 's/^/    /'
fi

# 4c. what must survive
need_pkgs=(xfce4-session xfce4-panel xfce4-settings xfce4-terminal xfwm4 xfdesktop4 thunar
           kasmvncserver python3 python3-yaml git zenity xdotool dbus-x11 openssl libcurl4t64 libcurl3t64-gnutls)
need_cmds=(Xvnc vncserver startxfce4 xfce4-session xfwm4 xfce4-panel xfdesktop xfsettingsd xfce4-terminal
           thunar python3 git zenity xdotool dbus-launch openssl gocmd cyverse-login node npm pip3 setpriv)
need_paths=(/opt/mesa/bin/python3 /dockerstartup/vnc_startup.sh /usr/share/kasmvnc/www/index.html
            /usr/bin/Xkasmvnc /usr/bin/kasmvncserver /etc/kasmvnc/kasmvnc.yaml "$home/data-store")
if [ "$variant" = agent ]; then
    need_cmds+=(ollama conda)
    need_paths+=(/usr/local/bin/ollama.bin /opt/conda/bin/conda /opt/conda/envs /usr/local/go/bin/go)
fi
for p in "${need_pkgs[@]}"; do
    if ! pkg_installed "$p"; then problem "required package is gone: $p"; fi
done
for f in "${need_paths[@]}"; do
    if [ ! -e "$f" ]; then problem "required path is gone: $f"; fi
done
if [ "$had_oubliette" = 1 ] && [ ! -d /opt/oubliette ]; then problem "/opt/oubliette is gone"; fi
missing=$(as_user /bin/bash -c 'for c in "$@"; do type -P -- "$c" >/dev/null || echo "$c"; done; exit 0' _ "${need_cmds[@]}" $agents_before)
if [ -n "$missing" ]; then
    while IFS= read -r l; do problem "required command is not on PATH for uid $uid: $l"; done <<<"$missing"
fi
# each survivor must also run, not merely exist (a purge can take a library)
run_check() {   # run_check <label> <command...>
    local label="$1"; shift
    if ! as_user "$@" >"$log" 2>&1; then problem "$label does not run: $(tail -n 2 "$log" | tr '\n' ' ')"; fi
}
run_check "Xvnc"                 Xvnc -version
run_check "system python3 with yaml" /usr/bin/python3 -c 'import yaml, ssl, sqlite3'
run_check "git"                  git --version
run_check "zenity"               zenity --version
run_check "gocmd"                gocmd --version
run_check "python-irodsclient in /opt/mesa" /opt/mesa/bin/python3 -c 'import irods'
run_check "node"                 node --version
if [ "$variant" = agent ]; then
    run_check "ollama"           /usr/local/bin/ollama.bin --version
    run_check "conda"            /opt/conda/bin/conda --version
fi

# the X programs need a display to run at all; check that their libraries resolve
for c in Xvnc xfce4-session xfwm4 xfce4-panel xfdesktop xfsettingsd xfce4-terminal thunar zenity xdotool; do
    bin=$(PATH="$CHECK_PATH" type -P -- "$c") || continue      # a missing command is reported above
    libs=$(ldd "$bin" 2>&1) || continue                        # not a dynamic executable
    case "$libs" in
        *"not found"*) problem "$c has unresolved libraries: $(printf '%s\n' "$libs" | awk '/not found/ {print $1}' | tr '\n' ' ')" ;;
    esac
done

# 4d. the offline settings, as the tools themselves report them to uid 1000
expect() {   # expect <label> <wanted> <command...>
    local label="$1" want="$2" got; shift 2
    got=$(as_user "$@" 2>"$log" | tr -d '\r' | tail -n 1) || got="(command failed)"
    if [ "$got" = "$want" ]; then echo "  $label: $got"
    else problem "$label is '$got', expected '$want' ($(tail -n 1 "$log"))"; fi
}
# (`pip config get` reads one level only; `pip config list` shows the merged result)
expect "pip (system)"                     "global.no-index='true'" /bin/bash -c "cd / && python3 -m pip config list | grep no-index"
if [ -x /opt/mesa/bin/pip ]; then
    expect "pip (/opt/mesa venv)"         "global.no-index='true'" /bin/bash -c "cd / && /opt/mesa/bin/pip config list | grep no-index"
fi
if [ -x /opt/oubliette/venv/bin/pip ]; then
    expect "pip (/opt/oubliette/venv)"    "global.no-index='true'" /bin/bash -c "cd / && /opt/oubliette/venv/bin/pip config list | grep no-index"
fi
if [ -x /opt/conda/bin/pip ]; then
    expect "pip (/opt/conda)"             "global.no-index='true'" /bin/bash -c "cd / && /opt/conda/bin/pip config list | grep no-index"
fi
if [ -n "$npm_dir" ]; then
    # with a ~/.npmrc in play (the base has one, for the prefix): see seed_check_home
    expect "npm registry"                 "http://127.0.0.1:9/" /bin/bash -c 'cd "$HOME" && test -f .npmrc && npm config get registry'
    expect "npm offline"                  "true"   /bin/bash -c 'cd "$HOME" && npm config get offline'
fi
if [ -x /opt/conda/bin/conda ]; then
    expect "conda offline"                "offline: True" /bin/bash -c "cd / && /opt/conda/bin/conda config --show offline"
fi
if [ -x /usr/local/go/bin/go ]; then
    expect "go GOPROXY"                   "off"    /bin/bash -c "cd / && /usr/local/go/bin/go env GOPROXY"
    expect "go GOTOOLCHAIN"               "local"  /bin/bash -c "cd / && /usr/local/go/bin/go env GOTOOLCHAIN"
fi
if command -v gem >/dev/null 2>&1; then
    expect "gem source"                   "http://127.0.0.1:9/" /bin/bash -c "cd / && gem sources"
fi
expect "git protocol.git.allow"           "never"  /bin/bash -c "cd / && git config --get protocol.git.allow"
# https must fail for want of the helper (test-oubliette.sh looks for this message)
https_err=$(as_user /bin/bash -c "cd / && git ls-remote https://127.0.0.1:9/oubliette-probe.git 2>&1; exit 0")
case "$https_err" in
    *"not a git command"*) echo "  git https: $https_err" | head -n 1 ;;
    *) problem "git ls-remote over https did not fail for want of a helper: $(printf '%s' "$https_err" | head -n 1)" ;;
esac

# ---------------------------------------------------------------------------
# Result
# ---------------------------------------------------------------------------
count_after=$(pkg_count); kib_after=$(pkg_kib)
section "result"
echo "dpkg packages: $count_before -> $count_after ($((count_before - count_after)) removed, $(((kib_before - kib_after) / 1024)) MiB by Installed-Size)"
echo "elapsed: $((SECONDS - started)) s"
if [ "${#problems[@]}" -gt 0 ]; then
    echo "remove-apps.sh: ${#problems[@]} problem(s):" >&2
    printf '  - %s\n' "${problems[@]}" >&2
    exit 1
fi
echo "remove-apps.sh: $variant variant clean"
