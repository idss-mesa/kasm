#!/bin/bash
# /dockerstartup/vnc_startup.sh — KASM Ubuntu Oubliette session startup.
#
# Runs as PID 1 (uid 1000), exec'd by /usr/local/sbin/oubliette-init, which has
# already replaced the launch environment with /etc/oubliette/session-env plus a
# short allow-list. On the agent image mesa-gpu-entrypoint sits in between.
#
# Derived from latest/vnc_startup.sh (the Kasm core startup). What differs:
#   * refuses to start without a valid IPLANT_USER / IPLANT_EXECUTION_ID: both
#     go into the watermark and every audit record;
#   * sources nothing from the home (~/.bashrc, ~/.env*) before the desktop;
#   * every vncserver argument is a literal. The DLP flags are space-separated:
#     vncserver only lets a command-line flag replace the YAML value in that
#     form, and `-config` leaves the user-writable ~/.vnc/kasmvnc.yaml unread;
#   * no audio, microphone, upload, gamepad, webcam, printer or recorder service;
#   * prints its own MESA_AUDIT lines (it is PID 1, so stdout is the container
#     log) and starts the audit forwarder for everything else;
#   * fail-secure: the session ends when Xvnc or the forwarder dies, stalls or
#     is stopped, when the clipboard tripwire fires, and at the maximum session
#     length. The window manager is restarted instead.
# On VICE an exit is a reset: the pod restarts the container in the same
# analysis with a fresh home.
set -u
umask 022

. /etc/oubliette/release   # OUB_VERSION OUB_TAG OUB_VARIANT OUB_BASE OUB_MAX_SESSION (root-owned)

SPOOL=/var/log/oubliette
AUDIT_COPY_DIR=$HOME/data-store/.oubliette
AUDIT_COPY=$AUDIT_COPY_DIR/audit.log
OUB_USER=
OUB_EXEC=
STOP_REASON=startup_error
COPY_BLOCKED=
# A pipe nobody writes to: `read -t N -u $TICK` is a sleep without a process.
exec {TICK}<> <(:)
# The audit forwarder's heartbeat arrives on this pipe. A pipe, not a file in the
# spool: the spool is the session user's, and PID 1 must not open anything there
# while it watches (a FIFO, or a lease on a file, holds the opener).
exec {HB}<> <(:)
XVNC_PID=
WM_PID=
FWD_PID=
BEACON_PID=0
BEACON_START=

# --- audit lines from PID 1 ---------------------------------------------------
json_str() {  # escape for a JSON string; control characters become spaces
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//[[:cntrl:]]/ }
    printf '%s' "$s"
}

audit_emit() {  # event [key value]...
    local line ev=$1
    shift
    printf -v line '{"t":%s,"src":"init","ev":"%s","user":"%s","exec_id":"%s"' "$EPOCHSECONDS" "$ev" "$OUB_USER" "$OUB_EXEC"
    while [ $# -ge 2 ]; do
        line+=",\"$1\":\"$(json_str "$2")\""
        shift 2
    done
    line="MESA_AUDIT v1 $line}"
    printf '%s\n' "$line"
    copy_append "$line"
    return 0
}

# Second copy on the working-directory volume: it outlives a container restart.
# The session user owns that directory, and opening a FIFO put in the copy's
# place blocks until someone reads it. PID 1 must never wait on that: its loop
# below is what ends the session when the audit forwarder or Xvnc is gone. So
# the append runs in a subshell that gets a second or two.
running() {  # pid: a process that has not finished. Read from /proc: inside
    # the EXIT trap bash has not reaped a finished child yet, and `kill -0`
    # still succeeds for it.
    local s
    read -r s < "/proc/$1/stat" 2>/dev/null || return 1
    s=${s##*) }
    [ "${s%% *}" != Z ]
}

copy_append() {  # line
    local w end=$((SECONDS + 2))
    [ -d "$AUDIT_COPY_DIR" ] || return 0
    ( [ ! -e "$AUDIT_COPY" ] || [ -f "$AUDIT_COPY" ] || exit 1
      printf '%s\n' "$1" >> "$AUDIT_COPY" ) 2>/dev/null &
    w=$!
    # by the clock, not by counting waits: anyone in the session can write to
    # TICK and make a wait return at once
    while running "$w" && [ "$SECONDS" -lt "$end" ]; do
        read -r -t 0.05 -u "$TICK" _
    done
    if running "$w"; then
        kill -KILL "$w" 2>/dev/null
        if [ -z "$COPY_BLOCKED" ]; then
            COPY_BLOCKED=1
            printf 'MESA_AUDIT v1 {"t":%s,"src":"init","ev":"tamper","user":"%s","exec_id":"%s","detail":"audit copy blocks on open"}\n' \
                "$EPOCHSECONDS" "$OUB_USER" "$OUB_EXEC"
        fi
    fi
    wait "$w" 2>/dev/null
    return 0
}

refuse() {  # reason, human message. Never echoes the offending value.
    audit_emit refusal reason "$1" detail "$2"
    echo "oubliette: refusing to start: $2" >&2
    exit 64
}

die() {  # reason
    STOP_REASON=$1
    exit 1
}

on_exit() {
    trap - EXIT
    audit_emit session_stop reason "$STOP_REASON" uptime_s "$SECONDS"
    # Nothing outlives PID 1 in the container; this only makes the stop orderly.
    local p
    for p in "$FWD_PID" "$WM_PID" "$XVNC_PID"; do
        [ -n "$p" ] && kill "$p" 2>/dev/null
    done
    return 0
}

# --- identity -----------------------------------------------------------------
# Both values are interpolated by vncserver into a single-quoted Xvnc argument
# and rendered into a fixed 256-character buffer, so they are checked here.
# Each is checked on its own first, so a refusal line still carries the one that
# is valid: only validated values ever reach an audit line.
IPLANT_USER=${IPLANT_USER-}
: "${IPLANT_EXECUTION_ID:=local}"
[[ $IPLANT_USER =~ ^[A-Za-z0-9._@-]{1,64}$ ]] && OUB_USER=$IPLANT_USER
[[ $IPLANT_EXECUTION_ID =~ ^[A-Za-z0-9-]{1,64}$ ]] && OUB_EXEC=$IPLANT_EXECUTION_ID
[ -n "$OUB_USER" ] \
    || refuse bad_user "IPLANT_USER is missing or malformed (length ${#IPLANT_USER}); VICE sets it to the CyVerse username"
[ -n "$OUB_EXEC" ] \
    || refuse bad_execution_id "IPLANT_EXECUTION_ID is malformed (length ${#IPLANT_EXECUTION_ID})"
export IPLANT_USER IPLANT_EXECUTION_ID

# Maximum session length: the baked value, which the environment can only shorten.
MAX_SESSION=$OUB_MAX_SESSION
if [[ ${OUBLIETTE_MAX_SESSION-} =~ ^[0-9]{1,9}$ ]] && [ "$OUBLIETTE_MAX_SESSION" -gt 0 ] \
    && [ "$OUBLIETTE_MAX_SESSION" -lt "$MAX_SESSION" ]; then
    MAX_SESSION=$OUBLIETTE_MAX_SESSION
fi
unset OUBLIETTE_MAX_SESSION

trap on_exit EXIT
trap 'STOP_REASON=signal; exit 0' TERM INT QUIT HUP
trap 'die policy_violation' USR1   # sent by the forwarder's clipboard tripwire

# --- audit spool and restart detection ------------------------------------------
[ -d "$SPOOL" ] && [ -w "$SPOOL" ] || die no_audit_spool
( umask 077; : >> "$SPOOL/exec.log"; : >> "$SPOOL/bash.log"; : >> "$SPOOL/events.log" ) || die no_audit_spool

RESTART=false
if [ -d "$HOME/data-store" ] && [ -w "$HOME/data-store" ]; then
    [ -s "$AUDIT_COPY" ] && RESTART=true
    ( umask 077; mkdir -p "$AUDIT_COPY_DIR" ) 2>/dev/null
fi

audit_emit session_start variant "$OUB_VARIANT" version "$OUB_TAG" base "$OUB_BASE" restart "$RESTART" \
    max_session_s "$MAX_SESSION" \
    policy "clipboard=off primary=off client_override=off watermark=user+execution_id dlp_log=info idle_disconnect_s=900 viewers=1"

# --- metrics beacon (unchanged MESA contract), in its own session so the --------
# forwarder can drop the commands it runs
if [ -x /usr/local/bin/mesa-metrics.sh ]; then
    # Nothing else runs yet, so a lock left in /tmp is a stale one (a container
    # restarted in place keeps /tmp, and the beacon would take its own PID in
    # that lock for another beacon).
    rm -rf "${TMPDIR:-/tmp}/.mesa-metrics.lock"
    setsid /usr/local/bin/mesa-metrics.sh </dev/null {TICK}>&- {HB}>&- &
    BEACON_PID=$!
    # Its start time goes to the forwarder with its PID: a session id alone
    # could be inherited by a later process once the beacon is gone. Read now,
    # while the PID cannot have been reused (nothing of the user's runs yet).
    if read -r _stat 2>/dev/null < "/proc/$BEACON_PID/stat"; then
        read -ra _f <<<"${_stat##*) }"
        BEACON_START=${_f[19]:-}
    fi
    unset _stat _f
fi

# --- per-user files --------------------------------------------------------------
mkdir -p "$HOME/.irods" "$HOME/.vnc" "$HOME/Desktop"
printf '{"irods_host": "data.cyverse.org", "irods_port": 1247, "irods_user_name": "%s", "irods_zone_name": "iplant"}\n' \
    "$IPLANT_USER" > "$HOME/.irods/irods_environment.json"

# Certificate named by /etc/kasmvnc/kasmvnc.yaml. KasmVNC serves plain HTTP
# (VICE's proxy terminates TLS) but vncserver checks that the file is readable.
openssl req -x509 -nodes -days 3650 -newkey rsa:2048 -keyout "$HOME/.vnc/self.pem" -out "$HOME/.vnc/self.pem" \
    -subj "/C=US/ST=AZ/L=None/O=None/OU=Oubliette/CN=kasm" >/dev/null 2>&1 || die no_certificate

# vncserver wants one write-capable user in ~/.kasmpasswd or it prompts on
# stdin. With -disableBasicAuth the file is never consulted; the password is
# random and never leaves this function.
kasm_password_file() {
    local pw hash
    pw=$(od -An -N16 -tx1 /dev/urandom) && pw=${pw//[[:space:]]/}
    [ ${#pw} -eq 32 ] || return 1
    hash=$(OUB_PW=$pw /usr/bin/python3 -I -W ignore -c \
        'import crypt, os; print(crypt.crypt(os.environ["OUB_PW"], "$5$kasm$"))') || return 1
    ( umask 077; printf 'kasm_user:%s:ow\n' "$hash" > "$HOME/.kasmpasswd" )
}
kasm_password_file || die no_password_file

# --- KasmVNC -----------------------------------------------------------------------
start_kasmvnc() {
    vncserver -kill :1 >/dev/null 2>&1 || rm -rf /tmp/.X1-lock /tmp/.X11-unix/X1
    rm -f "$HOME"/.vnc/*.pid
    echo "exit 0" > "$HOME/.vnc/xstartup"
    chmod +x "$HOME/.vnc/xstartup"

    # -disableBasicAuth, plain HTTP and 0.0.0.0 are what VICE needs: its proxy
    # does the authentication and its readiness probe is a plain GET /.
    vncserver :1 \
        -config /usr/share/kasmvnc/kasmvnc_defaults.yaml,/etc/kasmvnc/kasmvnc.yaml \
        -disableBasicAuth -select-de manual \
        -websocketPort 6901 -httpd /usr/share/kasmvnc/www -interface 0.0.0.0 \
        -FreeKeyMappings -PreferBandwidth -DynamicQualityMin 4 -DynamicQualityMax 7 \
        -SendCutText 0 -AcceptCutText 0 -SendPrimary 0 \
        -AllowOverride AcceptPointerEvents \
        -DLP_Log info {TICK}>&- {HB}>&- || return 1

    local pidfile
    for pidfile in "$HOME"/.vnc/*:1.pid; do
        [ -r "$pidfile" ] && read -r XVNC_PID < "$pidfile"
    done
    [ -n "$XVNC_PID" ] && kill -0 "$XVNC_PID" 2>/dev/null
}
start_kasmvnc || die xvnc_start_failed

XVNC_LOG=
for f in "$HOME"/.vnc/*:1.log; do
    [ -r "$f" ] && XVNC_LOG=$f
done
[ -n "$XVNC_LOG" ] || die xvnc_log_missing

xset -dpms >/dev/null 2>&1
xset s off >/dev/null 2>&1

# --- desktop -----------------------------------------------------------------------
start_window_manager() {
    /usr/bin/startxfce4 --replace >> "$HOME/.xfce-session.log" 2>&1 {TICK}>&- {HB}>&- &
    WM_PID=$!
}
start_window_manager

# --- audit forwarder ---------------------------------------------------------------
/usr/bin/python3 -I /opt/oubliette/bin/oubliette-audit \
    --user "$IPLANT_USER" --exec-id "$IPLANT_EXECUTION_ID" \
    --spool "$SPOOL" --xvnc-log "$XVNC_LOG" --copy "$AUDIT_COPY" \
    --drop-sid "$BEACON_PID" --drop-start "$BEACON_START" \
    --heartbeat-fd "$HB" {TICK}>&- &
FWD_PID=$!

echo "oubliette: session started for $IPLANT_USER (execution $IPLANT_EXECUTION_ID), ends after ${MAX_SESSION}s"

# --- monitor -----------------------------------------------------------------------
# Waits with a builtin (TICK, opened at the top): an external `sleep` every 3 s
# would itself be logged as a command for the whole session.
hb_changed=$SECONDS
wm_restarts=0
state_of() {  # process state letter from /proc/<pid>/stat, without forking
    local stat
    read -r stat < "/proc/$1/stat" 2>/dev/null || { REPLY=X; return; }
    stat=${stat##*) }
    REPLY=${stat%% *}
}

while :; do
    read -r -t 3 -u "$TICK" _ || :

    kill -0 "$XVNC_PID" 2>/dev/null || die xvnc_exited

    # forwarder: alive, not stopped (kill -0 passes for a SIGSTOPped process),
    # and still writing its heartbeat
    kill -0 "$FWD_PID" 2>/dev/null || die audit_forwarder_exited
    state_of "$FWD_PID"
    case $REPLY in T|t|Z|X) die audit_forwarder_stopped ;; esac
    # One bounded read of the heartbeat pipe: whatever arrived since the last
    # look counts as a beat. Nothing is opened here.
    hb=
    read -r -t 0.05 -N 4096 -u "$HB" hb 2>/dev/null
    if [ -n "$hb" ]; then
        hb_changed=$SECONDS
    elif [ $((SECONDS - hb_changed)) -ge 30 ]; then
        die audit_forwarder_stalled
    fi

    # an XFCE logout or crash restarts the desktop; it does not end the session
    if ! kill -0 "$WM_PID" 2>/dev/null; then
        wm_restarts=$((wm_restarts + 1))
        [ "$wm_restarts" -le 20 ] || die window_manager_loop
        audit_emit desktop_restart count "$wm_restarts"
        start_window_manager
    fi

    [ "$SECONDS" -lt "$MAX_SESSION" ] || die max_session
done
