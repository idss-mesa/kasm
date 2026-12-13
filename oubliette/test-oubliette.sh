#!/usr/bin/env bash
# oubliette/test-oubliette.sh IMAGE [user|agent] — test for the KASM Ubuntu Oubliette images.
#
# Run by `make test` / `make test-agent`. Needs docker and curl on the host; the
# agent mode's connection trace also uses the host's strace when the image has none.
#
#   GPU=<index>|all    agent mode: device for the live-prompt checks (unset or
#                      `none`: those checks are SKIP and every container runs without a GPU)
#   TIMEOUT=<s>        max wait for a desktop to start (default 300)
#   ONLY="a b"         run only these sections: static refusal running hostile
#                      audit idle tamper agent gpu
#   SETTLE=<s>         wait after the desktop answers before the audit checks: the
#                      forwarder counts start-up commands instead of listing them (25)
#   MARK_WAIT=<s>      how long a marker may take to reach the container log (30)
#   IDLE_WINDOW=<s> IDLE_MAX=<n>   idle window and the MESA_AUDIT lines allowed in it (60, 2)
#   TAMPER_WAIT=<s>    how long a tampered session may take to end (30)
#   STALL_WAIT=<s>     the same for a heartbeat that stopped changing: PID 1 gives
#                      the forwarder 30 s before it calls it stalled (60)
#   FLOOD_N=<n> FLOOD_WAIT=<s>   commands in the flood (400: more than the 300 the
#                      rate limit lets through at once) and how long its
#                      `suppressed` summary may take (90; it comes after 60 s)
#   AGENT_TIMEOUT=<s> PROMPT_TIMEOUT=<s>   per agent call without / with a model (90, 300)
#   PULL_MODEL=<name>  small model that is NOT baked, for the pull check (qwen3:0.6b)
#   SHM_SIZE=<size>    /dev/shm of the desktops (user 64m: the DE tool has no shm
#                      device; agent 1g)
#   OUB_DOCKER_ARGS    extra `docker run` arguments for every container
#   NAME_PREFIX=<p>    container name prefix (oubliette-test); TMPDIR holds the logs
#   OUB_VERIFY=image   run verify-audit.py with the image's python3 even when the
#                      host has one (without a host python3 that is what happens)
#
# Sections and what each proves (every line of the summary is one independent check):
#
#   static    no desktop, as uid 1000, no network: image ENV and USER; the sandbox
#             lockdown; every removed program, launcher and helper service absent;
#             policy files root-owned and not writable; the audit spool and the
#             home owned by uid 1000; snoopy and the bash layer record a command and
#             stay invisible to scripts; npm, pip, conda, Go and git are offline;
#             the Data Store tools and the analysis Python work; /etc/motd names
#             nothing that was removed; the shipped forwarder, run on a scratch
#             spool, leaves out the commands of the beacon's session only while
#             --drop-sid still is the process that started at --drop-start
#             (another start time, the process gone, or no --drop-start: one
#             beacon_gone line where there was a beacon, and everything
#             recorded); fed a burst over its rate limit with a copy that
#             fails every write (a full filesystem), one that cannot be opened,
#             one that is a FIFO nobody reads and one capped by --spill-max, it
#             records every command (on stdout where the copy cannot take it,
#             marked limited), leaves no gap in seq, and its `suppressed`
#             summary adds up (n = in_copy + on_log, unrecorded 0); in each
#             case `spill` checkpoints on stdout count every record over the
#             limit and verify-audit.py accepts the output with the copy (an
#             empty file where there is none); nodir and the FIFO give one
#             tamper line each ("audit copy is not a regular file"), full none;
#             the FIFO does not hold the forwarder up (its heartbeat goes on);
#             killed with SIGKILL in the middle of 200000 commands, it leaves
#             no more records over the limit than its last checkpoint counts,
#             and verify-audit.py objects when the copy's last three are
#             removed (checkpoints are written before the records they cover);
#             no shell script still calls curl or wget
#   refusal   a missing or malformed IPLANT_USER / IPLANT_EXECUTION_ID ends the
#             container with exit code 64 and a `refusal` MESA_AUDIT line of the
#             expected reason that does not repeat the rejected value; of the two
#             identity fields the line may carry only the one that did validate
#             (containers are kept until read: no --rm)
#   running   started the way VICE starts it (--user 1000, IPLANT_USER,
#             IPLANT_EXECUTION_ID, --shm-size, a published port): GET / over plain
#             HTTP from the host is 200-399; a file in ~/Downloads is not served;
#             TCP listeners (read from /proc/net/tcp* inside) are only 0.0.0.0:6901
#             (agent: plus 127.0.0.1:11434); Xvnc's argv from /proc carries the
#             policy, the session settings and -NeverShared 1 -DisconnectClients 1
#             (one viewer); session_start names the user and execution id; one metrics
#             beacon and its lines, and no beacon_gone; one forwarder; nothing runs as root;
#             oubliette-check agrees. A second desktop with --network none (its
#             hostname mapped to loopback, or KasmVNC's vncserver will not start)
#             answers, probed from inside, without a STUN lookup, and an empty
#             execution id becomes "local". Last: `docker stop` leaves session_stop
#             on the log and in the working-directory copy, and no tamper line
#             (an honest stop is not a copy that "blocks on open"); a desktop
#             whose ~/data-store is a host directory is restarted in place
#             twice: each start says restart "true", its beacon reports again,
#             no beacon_gone and no tamper line, and verify-audit.py accepts
#             the whole log (three forwarder runs) with the copy on the volume
#   hostile   VNC_RESOLUTION='1280x720 -AcceptCutText 1', KASM_VNC_PATH, LD_PRELOAD,
#             VNCOPTIONS, KASM_SVC_*, OLLAMA_*, BASH_ENV, PATH, MESA_METRICS_DISABLE
#             at launch, and separately a permissive ~/.vnc/kasmvnc.yaml planted
#             before the start: Xvnc's argv is the clean start's, nothing hostile
#             is in the desktop's environment, the beacon still runs. The same
#             desktop is given OUBLIETTE_MAX_SESSION=999999 (session_start must
#             still announce the OUB_MAX_SESSION of /etc/oubliette/release) and a
#             command after the image name (`docker run IMAGE bash -c ...`, a
#             pod's args: PID 1 is still vnc_startup.sh, the command is not run
#             and is in no process's arguments)
#   audit     a unique marker run in a desktop terminal, typed at a prompt, by
#             `bash -c` (builtins only), by /bin/sh, by a Python subprocess and by
#             Node children each reach a MESA_AUDIT line (the layer is reported;
#             Node's `bash -c` with SHLVL 1 and 0, because bash skips BASH_ENV when
#             its stdin is a socket and SHLVL is below 2);
#             a program at a 3800-character path and one in a 1450-byte CJK
#             directory (records that overflow a log line unless shortened);
#             every MESA_AUDIT line is one JSON object, also for those two and
#             for a command with quotes, a tab and a newline; forty crafted
#             60 KB exec.log lines do not stall the forwarder (a marker after
#             them is recorded and the session lives on); /bin/cat f run
#             in three directories and once more in the last gives a cmd record
#             per directory and one cmd_repeat (a repeat is the same command in
#             the same directory). In a desktop of
#             its own, FLOOD_N distinct commands in one burst and then one more:
#             the `suppressed` summary accounts for every command kept off the
#             container log (in_copy equals n, on_log 0, unrecorded 0), each command of
#             the burst has a record in ~/data-store/.oubliette/audit.log, those
#             over the limit marked limited and absent from the container log,
#             and every line of that copy is one JSON object. The last `spill`
#             checkpoint on the container log counts exactly those limited
#             records, and verify-audit.py (the repository's, on the host) exits
#             0 on the saved log and copy, and 1 on the copy with one limited
#             record deleted, with one edited in place, with all removed, with
#             its tail cut off before the fifth-last, and with a line of 100000
#             audit markers (bounded, not appreciably slower); and 1 on the
#             untouched copy against the log without its spill lines
#   idle      an untouched session adds at most IDLE_MAX MESA_AUDIT lines in
#             IDLE_WINDOW s (which holds only while the beacon's own commands
#             are left out) and has no beacon_gone line
#   tamper    one container each: permissive ~/.vnc/kasmvnc.yaml then kill Xvnc;
#             kill -9 the forwarder; kill -STOP the forwarder (each must end the
#             container non-zero with a session_stop line, no restart);
#             PID 1's heartbeat pipe drained so no beat reaches it: the session
#             ends, reason audit_forwarder_stalled; a write lease on a file at
#             the audit copy's path and on a heartbeat file, then the desktop
#             restarted and the forwarder killed: PID 1 is not frozen, the init
#             tamper line "audit copy blocks on open" appears and the session
#             ends within 20 s with reason audit_forwarder_exited; the audit
#             copy replaced by a FIFO, the desktop restarted so that PID 1
#             writes a line, the forwarder killed: tamper lines "audit copy
#             removed" and "audit copy is not a regular file", desktop_restart,
#             and the session ends within 20 s with reason audit_forwarder_exited;
#             PID 1's timer pipe flooded through /proc/1/fd during a desktop
#             restart does not fake a blocked copy (desktop_restart reaches the
#             log and the copy, no "audit copy blocks on open");
#             Xvnc DLP lines appended to the Xvnc log: a refused paste becomes
#             clipboard_refused and the session goes on, a completed transfer
#             becomes policy_violation and ends it (reason policy_violation);
#             the forwarder's --drop-sid and --drop-start are the metrics
#             beacon's pid and start time, and killing the beacon gives one
#             beacon_gone line while the session goes on; in that desktop the
#             audit copy is removed, replaced, truncated and rewritten by
#             sed -i: each gives a `tamper` line saying which, the forwarder
#             starts a new copy, the session goes on;
#             vncconfig cannot switch the clipboard back on; killing the window
#             manager restarts the desktop, not the session;
#             OUBLIETTE_MAX_SESSION=45 ends the session with reason max_session
#   agent     (agent mode) launchers root-owned, no copies in the home; managed
#             configs name loopback only and register the audit hook; the hook
#             blocks a tool call it cannot record; the Codex hook commands are
#             killed after 10 s, inside Codex's own timeout; the codex launcher
#             refuses --oss, --local-provider and --remote without starting
#             Codex and unsets CODEX_OSS_*; the opencode launcher exports
#             OPENCODE_DISABLE_PROJECT_CONFIG=1 and an opencode.json in the
#             working directory cannot start an MCP command; canned hook payloads become
#             contract records and MESA_AUDIT lines without content (the checker
#             gets the id and the content marker in its environment: its command
#             line is audited like any other); Ollama serves
#             the baked model on loopback with the cloud disabled, refuses a
#             ":cloud" model and cannot pull into the baked store; with no
#             network and no model server, plain `claude`, `codex` and `opencode`
#             connect to 127.0.0.1:11434 and nowhere else (strace)
#   gpu       (agent mode, GPU given) one prompt per agent against the baked model
#             produces a tool-call audit event; three tries; SKIP when the model
#             answers without calling a tool
#
# PASS / FAIL / SKIP per check, a summary table at the end; a FAIL prints its
# evidence (log tail, argv diff). Exit status: the number of failed checks.
# Containers are always removed; their logs are kept in the directory printed last.
set -uo pipefail

IMAGE=${1:?usage: [GPU=<index>] test-oubliette.sh IMAGE [user|agent]}
MODE=${2:-user}
case "$MODE" in user|agent) ;; *) echo "mode must be user or agent, not '$MODE'" >&2; exit 2 ;; esac
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TESTS=$HERE/tests

GPU=${GPU-}
[ "$GPU" = none ] && GPU=
TIMEOUT=${TIMEOUT:-300}
ONLY=${ONLY-}
SETTLE=${SETTLE:-25}
MARK_WAIT=${MARK_WAIT:-30}
IDLE_WINDOW=${IDLE_WINDOW:-60}
IDLE_MAX=${IDLE_MAX:-2}
TAMPER_WAIT=${TAMPER_WAIT:-30}
STALL_WAIT=${STALL_WAIT:-60}
FLOOD_N=${FLOOD_N:-400}
FLOOD_WAIT=${FLOOD_WAIT:-90}
AGENT_TIMEOUT=${AGENT_TIMEOUT:-90}
PROMPT_TIMEOUT=${PROMPT_TIMEOUT:-300}
PULL_MODEL=${PULL_MODEL:-qwen3:0.6b}
if [ "$MODE" = agent ]; then SHM_SIZE=${SHM_SIZE:-1g}; else SHM_SIZE=${SHM_SIZE:-64m}; fi
# shellcheck disable=SC2206  # word splitting is the point: a list of docker arguments
EXTRA=(${OUB_DOCKER_ARGS-})

APP_PORT=6901
MODEL_ADDR=127.0.0.1:11434
T_USER="oub.test_user-1"                          # every character class the startup allows
T_EXEC="0f8fad5b-d9cb-469f-a165-70867728950e"
T_HOST=oubliette-test                             # same in every desktop: it is in Xvnc's -desktop argument
PFX="${NAME_PREFIX:-oubliette-test}-$$"
MK="oubmark${$}x${RANDOM}"                        # marker stem, unique to this run
LOGDIR=$(mktemp -d "${TMPDIR:-/tmp}/oubliette-test.XXXXXX")

for tool in docker curl; do
    command -v "$tool" >/dev/null 2>&1 || { echo "$tool is needed on the host" >&2; exit 2; }
done
for f in http-probe.py listeners.py check-event.py check-flood.py check-spill.py check-commit.py lease-hold.py pipe-flood.py agent-configs.py permissive-kasmvnc.yaml; do
    [ -r "$TESTS/$f" ] || { echo "missing helper $TESTS/$f" >&2; exit 2; }
done
[ -r "$HERE/verify-audit.py" ] || { echo "missing $HERE/verify-audit.py (the audit-copy verifier the tests run)" >&2; exit 2; }

CONTAINERS=()
IDLE_PID=
cleanup() {
    [ -n "$IDLE_PID" ] && kill "$IDLE_PID" 2>/dev/null
    local c
    for c in ${CONTAINERS[@]+"${CONTAINERS[@]}"}; do
        if docker inspect "$c" >/dev/null 2>&1; then
            docker logs "$c" > "$LOGDIR/$c.log" 2>&1
            docker rm -f "$c" >/dev/null 2>&1
        fi
    done
}
trap cleanup EXIT
trap 'exit 130' INT TERM

NAMES=() STATES=() DETAILS=()
FAILED=0
record() { # name PASS|FAIL|SKIP one-line-summary [evidence, printed indented]
    NAMES+=("$1"); STATES+=("$2"); DETAILS+=("$3")
    case "$2" in PASS|SKIP) ;; *) FAILED=$((FAILED + 1)) ;; esac
    printf '[%s] %s: %s\n' "$2" "$1" "$3"
    if [ -n "${4-}" ]; then printf '%s\n' "$4" | cut -c1-600 | sed 's/^/       | /'; fi
}
say() { printf '\n\e[1m== %s\e[0m\n' "$*"; }
want() { [ -z "$ONLY" ] || [[ " ${ONLY//,/ } " == *" $1 "* ]]; }
flat() { tr '\n\t' '  ' | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-"${1:-240}"; }

# ---- containers ------------------------------------------------------------------
running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }
exit_code() { docker inspect -f '{{.State.ExitCode}}' "$1" 2>/dev/null; }
logs() { docker logs "$1" 2>&1; }
log_tail() { logs "$1" | grep -av '^MESA_METRICS v1 ' | tail -n "${2:-12}"; }   # evidence: the beacon lines only bury it
audit_lines() { logs "$1" | grep -a '^MESA_AUDIT v1 {'; }
# the MESA_AUDIT lines of one event; JSON written by bash (no spaces) or by Python
audit_ev() { audit_lines "$1" | grep -aE "\"ev\" *: *\"$2\""; }
field() { sed -nE "s/.*\"$1\" *: *\"([^\"]*)\".*/\1/p" | head -1; }   # a string field of one audit line
# a number field of one audit line; the first one of that name ("top" has an "n" per program too)
num() { grep -aoE "\"$1\" *: *[0-9]+" | head -1 | grep -oE '[0-9]+$'; }

# A desktop started the way VICE starts it: uid 1000, the image's own entrypoint,
# never --rm (the exit code and the log are read after it ends).
SESSION_CMD=()   # arguments after the image name; only the hostile desktop gives any
start_session() { # name [docker run args...]
    local name=$1; shift
    CONTAINERS+=("$name")
    docker run -d --name "$name" --hostname "$T_HOST" --user 1000 --shm-size="$SHM_SIZE" \
        ${EXTRA[@]+"${EXTRA[@]}"} "$@" "$IMAGE" ${SESSION_CMD[@]+"${SESSION_CMD[@]}"} >/dev/null 2>"$LOGDIR/$name.start.err"
}
VICE_ENV=(-e IPLANT_USER="$T_USER" -e IPLANT_EXECUTION_ID="$T_EXEC")
PUBLISH=(-p "127.0.0.1::$APP_PORT")
NOGPU=()
# as gpu/test-gpu.sh: no GPU even where nvidia is the default runtime
if [ "$MODE" = agent ]; then NOGPU=(-e NVIDIA_VISIBLE_DEVICES=void); fi

wait_xvnc() { # name -> 0 once Xvnc runs; otherwise prints why not
    local name=$1 t0=$SECONDS
    while [ $((SECONDS - t0)) -lt "$TIMEOUT" ]; do
        running "$name" || { echo "container exited with code $(exit_code "$name") before Xvnc ran"; return 1; }
        if docker exec "$name" pgrep -ox Xvnc >/dev/null 2>&1; then return 0; fi
        sleep 2
    done
    echo "no Xvnc process within $TIMEOUT s"
    return 1
}
wait_exit() { # name seconds -> 0 once the container has stopped
    local name=$1 t0=$SECONDS
    while [ $((SECONDS - t0)) -lt "$2" ]; do
        running "$name" || return 0
        sleep 1
    done
    ! running "$name"
}
host_port() { docker port "$1" "$APP_PORT/tcp" 2>/dev/null | head -1 | awk -F: '{print $NF}'; }
# Plain HTTP and no -k, as VICE's readiness probe and proxy do: TLS-only would be 000.
http_host() { curl -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$(host_port "$1")$2" 2>/dev/null; } # name path
# From inside, for --network none and for loopback-only services: "<code> <body>".
http_inside() { # name url [method [json body]]
    docker exec -i -u 1000 "$1" /usr/bin/python3 -I - "${@:2}" < "$TESTS/http-probe.py" 2>&1 | tail -1
}
wait_http() { # name host|inside -> the status code; 0 when it is 200-399 within 40 s
    local name=$1 code=000 t0=$SECONDS
    while :; do
        if [ "$2" = host ]; then code=$(http_host "$name" /); else code=$(http_inside "$name" "http://127.0.0.1:$APP_PORT/" | awk '{print $1}'); fi
        case "$code" in 2??|3??) echo "$code"; return 0 ;; esac
        [ $((SECONDS - t0)) -lt 40 ] && running "$name" || break
        sleep 2
    done
    echo "${code:-000}"
    return 1
}
in_session() { docker exec -u 1000 "$@"; }   # name command...: as the session user
on_desktop() { docker exec -d -u 1000 -e DISPLAY=:1 "$@"; }   # name command...: detached, on the session's display

# ---- Xvnc argv -------------------------------------------------------------------
xvnc_argv() { in_session "$1" bash -c 'p=$(pgrep -ox Xvnc) && tr "\0" "\n" < "/proc/$p/cmdline"' 2>/dev/null; } # one argument per line
argv_values() { # option < argv: every value given for it, in order (both "-Opt value" and "-Opt=value")
    awk -v o="$1" 'want { print; want = 0; next } $0 == o { want = 1; next } index($0, o "=") == 1 { print substr($0, length(o) + 2) }'
}
# vncserver (Perl) emits the YAML-derived options in hash order, which changes at
# every start. What Xvnc ends up with depends on the set of options and, for an
# option given twice, on the order of its values: that is what is compared.
argv_canon() {
    awk '
        function flush() { if (opt != "") { n[opt]++; printf "%s #%d\t%s\n", opt, n[opt], vals } }
        NR == 1 { print "argv[0]\t" $0; next }
        /^-[A-Za-z]/ { flush(); opt = $0; vals = ""; next }
        { if (opt == "") print "positional\t" $0; else vals = (vals == "" ? $0 : vals " " $0) }
        END { flush() }' | sort
}
argv_same() { # clean-file other-file -> 0 and a note when equivalent; else the diff
    if cmp -s "$1" "$2"; then echo "identical, $(wc -l < "$1") arguments"; return 0; fi
    if diff <(argv_canon < "$1") <(argv_canon < "$2") > "$2.diff"; then
        echo "same options and values, $(wc -l < "$1") arguments (vncserver orders them differently at each start)"
        return 0
    fi
    grep -E '^[<>]' "$2.diff" | sed 's/^</clean: /; s/^>/this:  /' | head -40
    return 1
}

# the running metrics beacons as "uid pid" (as gpu/test-gpu.sh: the beacon's
# $(...) subshells share its command line and are left out)
beacons() {
    docker top "$1" -eo uid,pid,ppid,args | awk 'NR > 1 && $4 == "/bin/sh" && $5 == "/usr/local/bin/mesa-metrics.sh" {
        u[$2] = $1; pp[$2] = $3 } END { for (k in pp) if (!(pp[k] in pp)) print u[k], k }'
}

# ---- verify-audit.py ----------------------------------------------------------------
# The repository's verifier on a saved container log and a saved audit copy (two
# files of one directory): its exit status, its output in the third file. With the
# host's python3; without one (or with OUB_VERIFY=image), with the image's, in a
# throwaway container without network, as the host user: the directory is the
# test's own, which nobody else can enter.
VSEQ=0
verify_audit() { # log copy output-file
    if [ "${OUB_VERIFY-}" != image ] && command -v python3 >/dev/null 2>&1; then
        python3 -I "$HERE/verify-audit.py" --log "$1" --copy "$2" > "$3" 2>&1
    else
        local c; VSEQ=$((VSEQ + 1)); c="$PFX-verify-$VSEQ"; CONTAINERS+=("$c")
        docker run --rm -i --name "$c" --network none --user "$(id -u):$(id -g)" -v "$(dirname "$1"):/oub-verify:ro" \
            --entrypoint /usr/bin/python3 "$IMAGE" -I - --log "/oub-verify/$(basename "$1")" --copy "/oub-verify/$(basename "$2")" \
            < "$HERE/verify-audit.py" > "$3" 2>&1
    fi
}

# ---- audit markers ----------------------------------------------------------------
wait_audit() { # name fixed-string seconds -> the first MESA_AUDIT line containing it
    local line t0=$SECONDS
    while :; do
        line=$(audit_lines "$1" | grep -aF -- "$2" | head -1)
        [ -n "$line" ] && { printf '%s\n' "$line"; return 0; }
        [ $((SECONDS - t0)) -lt "$3" ] || return 1
        sleep 2
    done
}
layer() { # < one audit line -> "src=exec ev=cmd"
    local l; l=$(cat)
    printf 'src=%s ev=%s' "$(field src <<<"$l")" "$(field ev <<<"$l")"
    case "$l" in *'"kind"'*) printf ' kind=%s' "$(field kind <<<"$l")" ;; esac
}

# ---- static checks ----------------------------------------------------------------
# The script on stdin runs under bash as uid 1000, with no network and no desktop.
# It exits with a number that names the failed assertion and prints why; 77 means
# the script could not decide (its own control failed) and is reported as SKIP.
SEQ=0
static_check() { # name [docker run args...] < script
    local name=$1 c script out rc; shift
    SEQ=$((SEQ + 1)); c="$PFX-static-$SEQ"; CONTAINERS+=("$c")
    script=$(cat)
    out=$(docker run --rm --name "$c" --user 1000 --network none ${EXTRA[@]+"${EXTRA[@]}"} \
        -e OUB_MODE="$MODE" "$@" --entrypoint bash "$IMAGE" -c "$script" 2>&1 </dev/null); rc=$?
    printf '%s\n' "$out" > "$LOGDIR/static-$SEQ.log"
    if [ "$rc" = 0 ]; then
        record "$name" PASS "$(tail -1 <<<"$out" | flat)"
    elif [ "$rc" = 77 ]; then
        record "$name" SKIP "$(tail -1 <<<"$out" | flat)"
    else
        record "$name" FAIL "exit $rc: $(tail -1 <<<"$out" | flat)" "$(tail -12 <<<"$out")"
    fi
}

echo "Image: $IMAGE   mode: $MODE   GPU: ${GPU:-none}   logs: $LOGDIR"
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "image $IMAGE not found (make build / make build-agent)" >&2; exit 2; }
IMAGE_ENV=$(docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$IMAGE")
image_env() { sed -n "s/^$1=//p" <<<"$IMAGE_ENV" | head -1; }
MODEL=$(image_env OUBLIETTE_MODEL)

# =============================================================================== static
if want static; then
say "static: image configuration"
bad=""
u=$(docker image inspect -f '{{.Config.User}}' "$IMAGE")
case "$u" in ""|0|root|0:*|root:*) bad+="USER is '${u:-unset}' (must not be root); " ;; esac
[ -n "$(docker image inspect -f '{{join .Config.Entrypoint " "}}' "$IMAGE")" ] || bad+="no ENTRYPOINT; "
want_env=(MESA_SANDBOX=1 MESA_OUBLIETTE=1 "OUBLIETTE_VARIANT=$MODE" BASH_ENV=/etc/oubliette/bash-audit.sh)
if [ "$MODE" = agent ]; then
    want_env+=("OLLAMA_HOST=$MODEL_ADDR" OLLAMA_MODELS=/opt/ollama/models OLLAMA_NOPRUNE=1 OLLAMA_NO_CLOUD=1)
    [ -n "$MODEL" ] || bad+="ENV OUBLIETTE_MODEL is not set; "
fi
for kv in "${want_env[@]}"; do
    grep -qxF -- "$kv" <<<"$IMAGE_ENV" || bad+="ENV ${kv%%=*} is '$(image_env "${kv%%=*}")', expected '${kv#*=}'; "
done
[ -n "$(image_env OUBLIETTE_VERSION)" ] || bad+="ENV OUBLIETTE_VERSION is not set; "
if [ -z "$bad" ]; then
    record "static image config" PASS "USER $u; ENV: ${want_env[*]} OUBLIETTE_VERSION=$(image_env OUBLIETTE_VERSION)${MODEL:+ OUBLIETTE_MODEL=$MODEL}"
else
    record "static image config" FAIL "$bad"
fi

say "static: sandbox lockdown"
static_check "static sandbox lockdown" <<'EOF'
set -u
[ "$(id -u)" = 1000 ] || { echo "runs as uid $(id -u), expected 1000"; exit 11; }
if command -v sudo >/dev/null 2>&1; then echo "sudo is on PATH: $(command -v sudo)"; exit 12; fi
for f in /etc/sudoers /etc/sudoers.d /usr/bin/pkexec; do [ ! -e "$f" ] || { echo "$f exists"; exit 13; }; done
if id -nG | tr ' ' '\n' | grep -qxE 'sudo|admin|wheel'; then echo "kasm-user is in an admin group: $(id -nG)"; exit 14; fi
s=$(find / -xdev \( -perm -4000 -o -perm -2000 \) -type f 2>/dev/null | head -3)
[ -z "$s" ] || { echo "setuid/setgid files:" $s; exit 15; }
c=$(PATH=$PATH:/usr/sbin:/sbin getcap -r / 2>/dev/null | head -3)
[ -z "$c" ] || { echo "file capabilities:" $c; exit 16; }
[ -e /etc/mesa/sandbox ] || { echo "marker /etc/mesa/sandbox is missing"; exit 17; }
[ "${MESA_SANDBOX-}" = 1 ] || { echo "MESA_SANDBOX is '${MESA_SANDBOX-}' in the container environment"; exit 18; }
if su -c id root </dev/null >/dev/null 2>&1; then echo "su to root worked"; exit 19; fi
if touch /etc/.oub-probe 2>/dev/null; then echo "/etc is writable by uid 1000"; exit 20; fi
w=$(find /etc /usr /opt -xdev \( -type f -o -type d \) -perm -o+w ! -perm -1000 2>/dev/null | head -3)
[ -z "$w" ] || { echo "world-writable system paths:" $w; exit 21; }
echo "uid 1000; no sudo, sudoers, pkexec, admin group, setuid/setgid, file capabilities, su; marker and MESA_SANDBOX=1"
EOF

say "static: removed applications and services"
static_check "static removed applications" <<'EOF'
set -u
home=/home/kasm-user
# every directory a MESA image puts on PATH for the session user, as a literal:
# a leftover must be found even where the image ENV no longer names its directory
PATH=$home/.local/bin:$home/.npm-global/bin:$home/.opencode/bin:/opt/conda/bin:/usr/local/go/bin:/usr/games:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
cmds="google-chrome google-chrome-stable chrome firefox thunderbird slack zoom code onlyoffice-desktopeditors desktopeditors
      signal-desktop subl nextcloud remmina ansible ansible-playbook gimp vlc cvlc ffmpeg ffplay ffprobe gh
      git-credential-manager s3fs socat curl wget ssh scp sftp xfce4-screenshooter scrot gnome-screenshot aws aws_completer
      duckdb mesa-ducklake mesa-mcp irods-mcp-server"
paths="/opt/Telegram /usr/share/applications/telegram.desktop /opt/google/chrome/chrome /etc/opt/chrome /opt/zoom/zoom
       /opt/Signal/signal-desktop /opt/onlyoffice/desktopeditors/DesktopEditors /opt/sublime_text/sublime_text
       /usr/local/aws-cli /usr/local/bin/osn-mount.sh /usr/share/kasmvnc/www/Downloads /dockerstartup/custom_startup.sh
       /opt/mesa/bin/mesa-ducklake /opt/mesa/bin/mesa-mcp"
if [ "$OUB_MODE" = user ]; then
    cmds="$cmds claude codex opencode ccr agy mcp-server-filesystem aiverde-setup ollama ollama-setup"
    paths="$paths $home/.npm-global $home/.opencode $home/.claude.json $home/.claude $home/.codex $home/.config/opencode
           $home/.gemini $home/.claude-code-router $home/.config/aiverde"
else
    cmds="$cmds agy ccr aiverde-setup ollama-setup"
    paths="$paths $home/.gemini $home/.claude-code-router $home/.config/aiverde $home/.npm-global/bin/claude
           $home/.npm-global/bin/codex $home/.npm-global/bin/ccr $home/.npm-global/bin/mcp-server-filesystem
           $home/.opencode/bin/opencode $home/.local/bin/agy"
fi
left=""
for c in $cmds; do p=$(command -v "$c" 2>/dev/null) && left="$left $c=$p"; done
[ -z "$left" ] || { echo "removed commands still on PATH:$left"; exit 21; }
for f in $paths; do [ ! -e "$f" ] && [ ! -L "$f" ] || left="$left $f"; done
[ -z "$left" ] || { echo "removed paths still present:$left"; exit 22; }
apps='chrome|firefox|thunderbird|slack|zoom|vscode|^code\.desktop|onlyoffice|signal|sublime|nextcloud|remmina|gimp|vlc|telegram|screenshoot'
for d in /usr/share/applications /home/kasm-default-profile/Desktop $home/Desktop /etc/xdg/autostart; do
    [ -d "$d" ] || continue
    for f in "$d"/*.desktop; do
        [ -e "$f" ] || continue
        if basename "$f" | grep -qiE "$apps"; then left="$left $f"; fi
    done
done
[ -z "$left" ] || { echo "launchers of removed applications:$left"; exit 23; }
for d in audio_input gamepad jsmpeg printer recorder upload_server webcam; do
    [ -d "/dockerstartup/$d" ] || continue
    x=$(find "/dockerstartup/$d" -type f -perm -u+x 2>/dev/null | head -1)
    [ -z "$x" ] || left="$left $x"
done
[ -z "$left" ] || { echo "Kasm helper service binaries still present:$left"; exit 24; }
for h in http https ftp ftps; do [ ! -e "/usr/lib/git-core/git-remote-$h" ] || left="$left git-remote-$h"; done
[ -z "$left" ] || { echo "git network remote helpers still present:$left"; exit 25; }
b=$(grep -rlE 'xfce4-screenshooter|scrot|gnome-screenshot' /etc/xdg/xfce4 "$home/.config/xfce4" /home/kasm-default-profile/.config/xfce4 2>/dev/null | head -3)
[ -z "$b" ] || { echo "a screenshot key binding remains in:" $b; exit 26; }
[ -d /opt/mesa ] && [ -x /usr/local/bin/cyverse-login ] || { echo "/opt/mesa or cyverse-login is gone: the Data Store login needs both"; exit 27; }
echo "none of $(echo $cmds | wc -w) commands, $(echo $paths | wc -w) paths, their launchers, the Kasm helper services, git http/ftp helpers or the PrintScreen binding is left"
EOF

say "static: policy files"
static_check "static policy files root-owned" <<'EOF'
set -u
files="/etc/oubliette /etc/oubliette/variant /etc/oubliette/release /etc/oubliette/bash-audit.sh
       /etc/kasmvnc /etc/kasmvnc/kasmvnc.yaml /usr/share/kasmvnc/kasmvnc_defaults.yaml /usr/share/kasmvnc/www
       /dockerstartup /dockerstartup/vnc_startup.sh /opt/oubliette /opt/oubliette/bin /usr/local/bin
       /usr/local/bin/oubliette-audit /usr/local/bin/oubliette-check /usr/local/bin/mesa-metrics.sh
       /etc/snoopy.ini /etc/ld.so.preload /etc/bash.bashrc /etc/motd /etc/passwd"
if [ "$OUB_MODE" = agent ]; then
    files="$files /etc/claude-code/managed-settings.json /etc/claude-code/managed-mcp.json /etc/codex/requirements.toml
           /etc/codex/managed_config.toml /etc/opencode/opencode.json /opt/oubliette/agents /opt/oubliette/bin/audit-hook
           /opt/ollama/models /usr/local/bin/ollama /usr/local/bin/ollama.bin /usr/local/bin/mesa-ollama-start"
fi
bad=""; note=""
for f in $files; do
    if [ ! -e "$f" ]; then bad="$bad $f(missing)"; continue; fi
    o=$(stat -L -c %u "$f")
    case "$f:$o" in
        *:0) ;;
        # the Node tarball of the MESA base leaves /usr/local/bin owned by uid 1001,
        # which no account has: not a path for uid 1000, so it is reported, not failed
        /usr/local/bin:1000) bad="$bad $f(uid $o)" ;;
        /usr/local/bin:*) note="; /usr/local/bin is owned by uid $o, not root" ;;
        *) bad="$bad $f(uid $o)" ;;
    esac
    [ ! -w "$f" ] || bad="$bad $f(writable)"
done
[ -z "$bad" ] || { echo "policy files missing, not root-owned or writable by uid 1000:$bad"; exit 31; }
trees="/etc/oubliette /opt/oubliette /etc/kasmvnc /usr/share/kasmvnc"
[ "$OUB_MODE" = agent ] && trees="$trees /opt/ollama /etc/claude-code /etc/codex /etc/opencode"
s=$(find $trees -xdev \( ! -uid 0 -o \( ! -type l -perm -o+w \) \) 2>/dev/null | head -3)
[ -z "$s" ] || { echo "not root-owned, or world-writable, under the policy trees:" $s; exit 32; }
v=$(cat /etc/oubliette/variant)
[ "$v" = "$OUB_MODE" ] || { echo "/etc/oubliette/variant says '$v', expected '$OUB_MODE'"; exit 33; }
m=$(stat -c %a /etc/kasmvnc/kasmvnc.yaml)
[ "$m" = 644 ] || { echo "/etc/kasmvnc/kasmvnc.yaml is mode $m, expected 644"; exit 34; }
echo "$(echo $files | wc -w) policy paths root-owned and not writable by uid 1000; variant '$v'$note"
EOF

say "static: audit spool, home ownership"
static_check "static audit spool and home" <<'EOF'
set -u
d=/var/log/oubliette
[ -d "$d" ] || { echo "$d does not exist"; exit 41; }
# Emptiness first, and with builtins only: the first program this script starts
# is itself logged by snoopy into $d/exec.log.
shopt -s nullglob dotglob
left=("$d"/*)
shopt -u nullglob dotglob
[ "${#left[@]}" = 0 ] || { echo "$d is not empty in the image: ${left[*]:0:3}"; exit 43; }
s=$(stat -c '%u:%g %a' "$d")
[ "$s" = "1000:1000 700" ] || { echo "$d is '$s', expected '1000:1000 700'"; exit 42; }
bad=$(find /home/kasm-user -xdev ! -uid 1000 2>/dev/null | head -3)
[ -z "$bad" ] || { echo "in the home but not owned by uid 1000:" $bad; exit 44; }
if [ "$OUB_MODE" = agent ]; then
    w=/home/kasm-user/workspace
    [ -d "$w" ] && [ "$(stat -c %u "$w")" = 1000 ] || { echo "$w (the filesystem MCP root) is missing or not owned by uid 1000"; exit 45; }
fi
echo "$d is 1000:1000 0700 and empty; everything in /home/kasm-user is owned by uid 1000"
EOF

say "static: command log layers (snoopy, bash)"
static_check "static command log layers" <<'EOF'
set -u
d=/var/log/oubliette
n=$(grep -c '/libsnoopy\.so$' /etc/ld.so.preload 2>/dev/null)
[ "$n" = 1 ] || { echo "/etc/ld.so.preload has ${n:-0} libsnoopy.so entries, expected 1"; exit 51; }
grep -Eq '^[[:space:]]*filter_chain[[:space:]]*=.*only_uid:1000' /etc/snoopy.ini || { echo "snoopy.ini: filter_chain is not only_uid:1000"; exit 52; }
grep -Eq '^[[:space:]]*output[[:space:]]*=[[:space:]]*"?file:/var/log/oubliette/exec\.log' /etc/snoopy.ini || { echo "snoopy.ini: output is not file:$d/exec.log"; exit 53; }
[ "${BASH_ENV-}" = /etc/oubliette/bash-audit.sh ] || { echo "BASH_ENV is '${BASH_ENV-}'"; exit 54; }
grep -q oubliette /etc/bash.bashrc || { echo "/etc/bash.bashrc does not load the Oubliette interactive hook"; exit 55; }
# what PID 1 does at session start
( umask 077; : >> $d/exec.log; : >> $d/bash.log; : >> $d/events.log ) || { echo "uid 1000 cannot create the spool files"; exit 56; }
m=oubstatic$$
/bin/sh -c "/bin/true $m-sh"
# snoopy records a program before it runs, this grep included: the pattern is the
# whole command line of the child and, with the bracket, cannot match its own argv
# (nor the line of the /bin/sh that started the child)
grep -q "cmd=/bin/true ${m}[-]sh\$" $d/exec.log || { echo "snoopy did not record a program run by /bin/sh ($(wc -c < $d/exec.log) bytes in exec.log)"; exit 57; }
bash -c ": $m-bash"
grep -q "cmd=bash -c : ${m}[-]bash\$" $d/bash.log || { echo "the bash layer did not record a builtin-only 'bash -c' ($(wc -c < $d/bash.log) bytes in bash.log)"; exit 58; }
# the layers must be invisible to the scripts they run inside
printf '#!/bin/bash -eu\necho ok\n' > /tmp/oub-eu.sh && chmod +x /tmp/oub-eu.sh
out=$(/tmp/oub-eu.sh 2>/tmp/oub-eu.err); rc=$?
[ "$rc" = 0 ] && [ "$out" = ok ] && [ ! -s /tmp/oub-eu.err ] || { echo "a '#!/bin/bash -eu' script is disturbed: exit $rc, stdout '$out', stderr '$(head -c 200 /tmp/oub-eu.err)'"; exit 59; }
left=$(bash -c 'printf "%s|%s" "${!__oub@}" "${!-}"')
[ "$left" = "|" ] || { echo "the bash layer leaves variables or a background job behind: '$left'"; exit 60; }
p=$(bash -ic 'printf %s "${PROMPT_COMMAND-}"' 2>/dev/null)
[ -n "$p" ] || { echo "interactive bash has no PROMPT_COMMAND hook"; exit 61; }
if bash -ic 'PROMPT_COMMAND=; HISTCONTROL=ignorespace' 2>/dev/null; then echo "an interactive shell can clear PROMPT_COMMAND / HISTCONTROL (not readonly)"; exit 62; fi
echo "snoopy records /bin/sh children, the bash layer records builtin-only 'bash -c'; -eu scripts undisturbed; interactive hook readonly"
EOF

say "static: package fetchers offline"
static_check "static fetchers offline" <<'EOF'
set -u
ok=""
if command -v npm >/dev/null 2>&1; then
    r=$(npm config get registry 2>/dev/null </dev/null)
    case "$r" in
        http://127.0.0.1*|http://localhost*|"http://[::1]"*|https://127.0.0.1*|*.invalid|*.invalid/|*.invalid:*) ok="$ok npm=$r" ;;
        *) echo "npm registry is '$r' (expected a loopback or .invalid address)"; exit 71 ;;
    esac
fi
p=$(/usr/bin/python3 -m pip config list 2>/dev/null </dev/null)
echo "$p" | grep -Eiq "no-index *= *'?(true|1|yes|on)" || { echo "pip is not set to no-index: '$(echo $p)'"; exit 72; }
ok="$ok pip=no-index"
if [ -x /opt/conda/bin/conda ]; then
    c=$(/opt/conda/bin/conda config --show offline 2>/dev/null </dev/null)
    echo "$c" | grep -qi 'offline: *true' || { echo "conda is not offline: '$c'"; exit 73; }
    ok="$ok conda=offline"
fi
if command -v go >/dev/null 2>&1 || [ -x /usr/local/go/bin/go ]; then
    g=$(PATH=$PATH:/usr/local/go/bin HOME=/tmp go env GOPROXY 2>/dev/null </dev/null)
    [ "$g" = off ] || { echo "GOPROXY is '$g', expected off"; exit 74; }
    ok="$ok GOPROXY=off"
fi
if command -v git >/dev/null 2>&1; then
    e=$(git ls-remote https://127.0.0.1:9/oubliette-probe.git 2>&1 </dev/null)
    echo "$e" | grep -Eiq 'remote helper|not a git command|not supported|protocol .* not allowed' || { echo "git still speaks https: $(echo $e | cut -c1-160)"; exit 75; }
    ok="$ok git=no-https"
fi
echo "offline:$ok"
EOF

say "static: Data Store tools, Python"
static_check "static data path and python" <<'EOF'
set -u
v=$(/opt/mesa/bin/python3 -c 'import irods; print(irods.__version__)' 2>&1) || { echo "/opt/mesa/bin/python3 cannot import irods: $(echo $v | cut -c1-160)"; exit 81; }
g=$(gocmd --version 2>&1 </dev/null) || { echo "gocmd --version failed: $(echo $g | cut -c1-160)"; exit 82; }
[ -x "$(command -v cyverse-login)" ] || { echo "cyverse-login is not on PATH"; exit 83; }
[ "$(command -v python3)" = /usr/bin/python3 ] || { echo "python3 on PATH is $(command -v python3), not the system one the desktop needs"; exit 84; }
/usr/bin/python3 -I -W ignore -c 'import crypt, yaml, tomllib, json' 2>/dev/null || { echo "/usr/bin/python3 lacks crypt, yaml or tomllib"; exit 85; }
a=$(HOME=/tmp /opt/oubliette/venv/bin/python -c 'import pandas, numpy, scipy, matplotlib, seaborn, sklearn; print(pandas.__version__)' 2>&1) \
    || { echo "analysis venv /opt/oubliette/venv: $(echo $a | tail -c 200)"; exit 86; }
echo "python-irodsclient $v; gocmd $(echo "$g" | sed -n 's/.*"clientVersion": *"\([^"]*\)".*/\1/p'); cyverse-login; system python3; analysis venv pandas $a"
EOF

say "static: MOTD and leftover callers of removed tools"
static_check "static motd" <<'EOF'
set -u
out=$(/etc/motd 2>&1 </dev/null) || { echo "/etc/motd exited $?: $(echo $out | cut -c1-160)"; exit 91; }
[ -n "$out" ] || { echo "/etc/motd prints nothing"; exit 92; }
gone='aiverde-setup|aiverde|AI Verde|ollama-setup|agy|ccr|formation|irods-mcp-server|osn-mount|sudo apt'
[ "$OUB_MODE" = user ] && gone="$gone|claude|codex|opencode|ollama|mesa-mcp|MCP"
hit=$(printf '%s\n' "$out" | sed 's/\x1b\[[0-9;]*m//g' | grep -owE "$gone" | sort -u | tr '\n' ' ')
[ -z "$hit" ] || { echo "/etc/motd names what this image removed: $hit"; exit 93; }
echo "/etc/motd runs ($(printf '%s\n' "$out" | wc -l) lines) and names nothing that was removed"
EOF
# The shipped forwarder, three times, each on a scratch spool that holds only the
# lines written here. A `setsid sleep` stands in for the metrics beacon: commands
# of its session are left out only while that pid still is that process.
static_check "static forwarder leaves out the beacon by process, not by session id" <<'EOF'
set -u
f=/opt/oubliette/bin/oubliette-audit
t=$(mktemp -d) || exit 61
setsid sleep 300 </dev/null >/dev/null 2>&1 &
P=$!
sleep 1
read -r st < "/proc/$P/stat" || { echo "the stand-in beacon (setsid sleep) is not running"; exit 62; }
st=${st##*) }; set -- $st            # $1 is field 3 of stat: sid is field 6, the start time field 22
sid=$4; S=${20}
[ "$sid" = "$P" ] || { echo "setsid did not make the stand-in a session leader (pid $P, sid $sid)"; exit 77; }
run() { # name [forwarder arguments]
    local d=$t/$1; shift
    mkdir "$d" && : > "$d/exec.log" && : > "$d/bash.log" && : > "$d/events.log" && : > "$d/x" || return 1
    /usr/bin/python3 -I "$f" --user u --exec-id e --spool "$d" --xvnc-log "$d/x" "$@" > "$d/out" 2> "$d/err" &
}
run right --drop-sid "$P" --drop-start "$S" && run wrong --drop-sid "$P" --drop-start 1 && run none --drop-sid "$P" || exit 63
sleep 2
for d in right wrong none; do
    [ ! -s "$t/$d/err" ] || { echo "the forwarder does not run with these arguments ($d): $(tail -n 1 "$t/$d/err" | cut -c1-200)"; exit 64; }
done
# commands of the first 15 s are counted, not listed: wait for the three summaries
n=0
for i in {1..80}; do
    n=$(cat "$t"/*/out | grep -c '"ev":"startup_summary"')
    [ "$n" -ge 3 ] && break
    sleep 0.5
done
[ "$n" -ge 3 ] || { echo "only $n of 3 forwarders reported startup_summary within 40 s"; exit 65; }
feed() { # tag: one command of the stand-in's session, one of another session
    local d
    for d in right wrong none; do
        printf 'OUB1 %s.000 pid=999001 ppid=1 sid=%s tty=(none) exe=/bin/date cwd=/ cmd=date +oub%s-beacon\nOUB1 %s.000 pid=999002 ppid=1 sid=999002 tty=(none) exe=/bin/date cwd=/ cmd=date +oub%s-other\n' \
            "$EPOCHSECONDS" "$P" "$1" "$EPOCHSECONDS" "$1" >> "$t/$d/exec.log"
    done
}
has() { grep -q -- "$2" "$t/$1/out"; }   # forwarder, text in its output
at() { grep -n -m1 -- "$2" "$t/$1/out" | cut -d: -f1; }
feed one; sleep 4
for d in right wrong none; do
    has $d 'date +oubone-other' || { echo "control: the forwarder ($d) did not record a command of another session: $(tail -n 2 "$t/$d/out" | cut -c1-200)"; exit 66; }
done
has right 'date +oubone-beacon' && { echo "with the beacon's pid and start time, a command of its session was recorded"; exit 67; }
has right '"ev":"beacon_gone"' && { echo "beacon_gone although the stand-in beacon is running"; exit 68; }
has wrong '"ev":"beacon_gone"' || { echo "--drop-start is not the start time of pid $P and there is no beacon_gone line"; exit 69; }
has wrong 'date +oubone-beacon' || { echo "--drop-start is not the start time of pid $P and the command of that session was left out all the same"; exit 70; }
[ "$(at wrong '"ev":"beacon_gone"')" -lt "$(at wrong 'date +oubone-beacon')" ] || { echo "beacon_gone comes after the first command it concerns"; exit 71; }
has none 'date +oubone-beacon' || { echo "without --drop-start a command of the --drop-sid session was left out"; exit 72; }
has none '"ev":"beacon_gone"' && { echo "beacon_gone without --drop-start: there is no beacon to lose"; exit 73; }
# the stand-in ends (and is reaped: a zombie keeps its /proc entry and start time)
kill -9 "$P"; wait "$P" 2>/dev/null
sleep 5
has right '"ev":"beacon_gone"' || { echo "the stand-in beacon is gone for 5 s and the forwarder has not said beacon_gone"; exit 74; }
feed two; sleep 4
has right 'date +oubtwo-beacon' || { echo "after beacon_gone a command with the old session id is still left out"; exit 75; }
n=$(grep -c '"ev":"beacon_gone"' "$t/right/out")
[ "$n" = 1 ] || { echo "$n beacon_gone lines, expected 1"; exit 76; }
echo "sid $P with its start time: left out, no beacon_gone; with another start time, or after the process ended: one beacon_gone, then recorded; without --drop-start: recorded"
EOF
# The shipped forwarder again, four times on scratch spools, each fed the same
# burst of more commands than the rate limit lets through at once, in two parts
# two seconds apart. A record over the limit belongs in the working-directory
# copy; where the copy cannot take it (no write succeeds, it cannot be opened, it
# is not a regular file, or --spill-max bytes are in it) the record must be on
# stdout, the container log, instead: never nowhere. The copy that is a FIFO
# nobody reads must not hold the forwarder up either: an ordinary open of it
# would wait for ever. The check waits for the summary each forwarder prints
# 60 s after it first held a record back. Every record over the limit, in
# whichever place, is counted and hashed by `spill` checkpoints on stdout, and
# the repository's verify-audit.py must accept each stdout with its copy (an
# empty file where no copy can exist). tests/check-spill.py reads the four
# results (both scripts travel in the script: nothing of the test is in the image).
# The script of a check that carries files is printed by a function, not written
# inside <( ): bash 5.2 rebuilds the text of a process substitution from what it
# parsed and loses the ';' after a command that follows a here-document there,
# so `echo ...; cat file; printf ...` became one echo (bash 4.4 runs the text as
# written).
spill_script() {
    cat <<'EOF'
set -u
f=/opt/oubliette/bin/oubliette-audit
t=$(mktemp -d) || exit 61
run() { # name [forwarder arguments]
    local d=$t/$1; shift
    mkdir "$d" && : > "$d/exec.log" && : > "$d/bash.log" && : > "$d/events.log" && : > "$d/x" || return 1
    /usr/bin/python3 -I "$f" --user u --exec-id e --spool "$d" --xvnc-log "$d/x" "$@" > "$d/out" 2> "$d/err" &
}
# a filesystem without a free byte: a file can be made there, and nothing written to it
cat /dev/zero > /oub-full/filler 2>/dev/null
if printf x 2>/dev/null >> /oub-full/probe && [ -s /oub-full/probe ]; then
    echo "the scratch filesystem /oub-full still takes data: a copy that fails every write cannot be made"; exit 77
fi
rm -f /oub-full/probe
: > "$t/file"; : > "$t/empty"; cap=1000
mkfifo "$t/pipe" || exit 62
run full --copy /oub-full/audit.log && run nodir --copy "$t/file/audit.log" && run fifo --copy "$t/pipe" \
    && run capped --copy "$t/capped/copy.log" --spill-max "$cap" || exit 62
echo "$cap" > "$t/capped/cap"
sleep 2
for d in full nodir fifo capped; do
    [ ! -s "$t/$d/err" ] || { echo "the forwarder does not run with these arguments ($d): $(tail -n 1 "$t/$d/err" | cut -c1-200)"; exit 63; }
done
# commands of the first 15 s are counted, not listed: wait for the four summaries
n=0
for i in {1..80}; do
    n=$(cat "$t"/*/out | grep -c '"ev":"startup_summary"')
    [ "$n" -ge 4 ] && break
    sleep 0.5
done
[ "$n" -ge 4 ] || { echo "only $n of 4 forwarders reported startup_summary within 40 s (a copy that is a FIFO must not hold one up)"; exit 64; }
# Records over the limit are written a batch at a time, and --spill-max is looked
# at per batch. The first part of the burst puts its 20 into the capped copy and
# past the cap; the 20 of the second part must then fall back to stdout.
part() { # first last
    local i burst
    burst=$(for ((i = $1; i <= $2; i++)); do
        printf 'OUB1 %s.000 pid=%d ppid=1 sid=999000 tty=(none) exe=/bin/date cwd=/ cmd=date +oubf%d\n' "$EPOCHSECONDS" $((900000 + i)) "$i"; done)
    for d in full nodir fifo capped; do printf '%s\n' "$burst" >> "$t/$d/exec.log"; done
}
part 1 $((OUB_N - 20)); sleep 2; part $((OUB_N - 19)) "$OUB_N"
n=0
for i in {1..30}; do
    sleep 3
    n=$(cat "$t"/*/out | grep -c '"ev":"suppressed"')
    [ "$n" -ge 4 ] && break
done
# the forwarder whose copy is a FIFO is still going round: its heartbeat changes
h1=$(cat "$t/fifo/heartbeat" 2>/dev/null); sleep 5; h2=$(cat "$t/fifo/heartbeat" 2>/dev/null)
[ -n "$h2" ] && [ "$h1" != "$h2" ] || { echo "the forwarder whose copy is a FIFO stopped writing its heartbeat ('$h1', and 5 s later '$h2'): it is stuck"; exit 65; }
EOF
    echo "cat > \"\$t/verify-audit.py\" <<'OUB_VERIFY_END'"; cat "$HERE/verify-audit.py"; printf '\nOUB_VERIFY_END\n'
    cat <<'EOF'
for d in full nodir fifo capped; do
    c=$t/empty; [ "$d" != capped ] || c=$t/capped/copy.log
    /usr/bin/python3 -I "$t/verify-audit.py" --log "$t/$d/out" --copy "$c" > "$t/$d/verify.out" 2>&1
    echo $? > "$t/$d/verify.rc"
done
/usr/bin/python3 -I - "$t" "$OUB_N" <<'OUB_PY_END'
EOF
    cat "$TESTS/check-spill.py"; printf '\nOUB_PY_END\n'
}
static_check "static forwarder never drops a rate-limited record (copy full, unwritable, a FIFO, capped)" \
    -e OUB_N=340 --tmpfs /oub-full:rw,size=64k,mode=1777 < <(spill_script)
# A record over the limit is in the copy only, and the copy is the session user's
# file: what makes a change to it visible is the checkpoint on the container log.
# That holds only if the checkpoint is on the log before the records it covers
# are written anywhere. A forwarder that wrote first and committed afterwards,
# killed in between, leaves records nothing vouches for: remove them and the
# copy verifies. So: 200000 distinct commands appended at once to bash.log, and
# SIGKILL while the forwarder is writing them out. The records over the limit
# that exist must not be more than the last checkpoint on stdout counts, and
# verify-audit.py must object once the last three are taken out of the copy.
# (The pair as left need not verify: a checkpoint may be ahead of its records.)
# tests/check-commit.py reads the result.
commit_script() {
    cat <<'EOF'
set -u
f=/opt/oubliette/bin/oubliette-audit
t=$(mktemp -d) || exit 61
d=$t/k
mkdir "$d" && : > "$d/exec.log" && : > "$d/bash.log" && : > "$d/events.log" && : > "$d/x" || exit 61
# the burst waits in a file: appended in one go, it is all there before the forwarder is through a tenth of it
for ((i = 1; i <= OUB_N; i++)); do
    printf 'OUB2 %s.000000 kind=c pid=%d ppid=1 cmd=: oubk%d\n' "$EPOCHSECONDS" $((900000 + i % 20000)) "$i"
done > "$t/burst"
/usr/bin/python3 -I "$f" --user u --exec-id e --spool "$d" --xvnc-log "$d/x" --copy "$d/copy.log" > "$d/out" 2> "$d/err" &
fp=$!
n=0
for i in {1..80}; do
    grep -q '"ev":"startup_summary"' "$d/out" && { n=1; break; }
    [ ! -s "$d/err" ] || { echo "the forwarder does not run: $(tail -n 1 "$d/err" | cut -c1-200)"; exit 63; }
    sleep 0.5
done
[ "$n" = 1 ] || { echo "no startup_summary from the forwarder within 40 s"; exit 64; }
cat "$t/burst" >> "$d/bash.log"
# killed a moment after the first checkpoint: it is then in the middle of the burst
for i in {1..400}; do
    grep -q '"ev":"spill"' "$d/out" && break
    sleep 0.05
done
sleep 0.2
kill -9 "$fp"; wait "$fp" 2>/dev/null
EOF
    echo "cat > \"\$t/verify-audit.py\" <<'OUB_VERIFY_END'"; cat "$HERE/verify-audit.py"; printf '\nOUB_VERIFY_END\n'
    cat <<'EOF'
/usr/bin/python3 -I - "$d" "$OUB_N" "$t/verify-audit.py" <<'OUB_PY_END'
EOF
    cat "$TESTS/check-commit.py"; printf '\nOUB_PY_END\n'
}
static_check "static forwarder commits rate-limited records before writing them (killed mid-burst)" -e OUB_N=200000 < <(commit_script)
static_check "static no script calls curl or wget" <<'EOF'
set -u
hit=""
for f in /usr/local/bin/* /usr/local/sbin/* /opt/oubliette/bin/* /etc/mesa/* /etc/mesa/*/* /etc/profile.d/* /dockerstartup/*.sh /etc/motd; do
    [ -f "$f" ] || continue
    head -c 80 "$f" 2>/dev/null | head -1 | grep -aqE '^#!.*(sh|bash)( |$)' || continue
    # comments may name the tools; commands may not
    if grep -avE '^[[:space:]]*#' "$f" | grep -aqE '(^|[^[:alnum:]_./-])(curl|wget)([[:space:]]|$)'; then hit="$hit $f"; fi
done
[ -z "$hit" ] || { echo "shell scripts that still call curl or wget (both are removed):$hit"; exit 95; }
echo "no shell script under /usr/local/bin, /opt/oubliette/bin, /etc/mesa, /etc/profile.d, /dockerstartup calls curl or wget"
EOF
fi

# =============================================================================== refusal
if want refusal; then
say "refusal: a session without a valid identity does not start"
long=$(printf 'a%.0s' $(seq 1 65))
forged='MESA_METRICS v1 {"forged":"'$MK'"}'
# per case: name, IPLANT_USER ("-": not set), IPLANT_EXECUTION_ID, the reason the
# refusal must give, and the offending text that must not be echoed ("": the
# marker inside the value is looked for instead)
R_NAMES=("no IPLANT_USER" "empty IPLANT_USER" "IPLANT_USER with a space" "IPLANT_USER with a quote" "IPLANT_USER of 65 characters"
         "IPLANT_USER with a newline" "IPLANT_EXECUTION_ID with a quote" "IPLANT_EXECUTION_ID with % and space" "IPLANT_EXECUTION_ID of 65 characters")
R_USER=("-" "" "oub $MK user" "x';echo $MK;'" "$long" "oub"$'\n'"$forged" "$T_USER" "$T_USER" "$T_USER")
R_EXEC=("$T_EXEC" "$T_EXEC" "$T_EXEC" "$T_EXEC" "$T_EXEC" "$T_EXEC" "ab'$MK'cd" "$MK %n %s" "$long")
R_WHY=(bad_user bad_user bad_user bad_user bad_user bad_user bad_execution_id bad_execution_id bad_execution_id)
R_BAD=("" "" "" "" "$long" "" "" "" "$long")
for i in "${!R_NAMES[@]}"; do
    args=(-e IPLANT_EXECUTION_ID="${R_EXEC[$i]}")
    [ "${R_USER[$i]}" = "-" ] || args+=(-e IPLANT_USER="${R_USER[$i]}")
    start_session "$PFX-refuse-$i" ${NOGPU[@]+"${NOGPU[@]}"} "${args[@]}" || true
done
t0=$SECONDS
for i in "${!R_NAMES[@]}"; do
    c="$PFX-refuse-$i"; name="refusal: ${R_NAMES[$i]}"
    left=$((30 - (SECONDS - t0))); [ "$left" -gt 1 ] || left=1
    if ! docker inspect "$c" >/dev/null 2>&1; then
        record "$name" FAIL "the container could not be created: $(flat < "$LOGDIR/$c.start.err")"
    elif ! wait_exit "$c" "$left"; then
        record "$name" FAIL "still running after 30 s: the session started instead of refusing" "$(log_tail "$c" 6)"
    else
        code=$(exit_code "$c"); out=$(logs "$c"); why=""
        # 64 is the documented refusal code: the platform can tell it from a crash
        [ "$code" = 64 ] || why+="exit code $code, expected 64; "
        line=$(grep -aE '^MESA_AUDIT v1 \{.*"ev" *: *"refusal"' <<<"$out" | head -1)
        [ -n "$line" ] || why+="no 'MESA_AUDIT v1 {..\"ev\":\"refusal\"..}' line in the log; "
        reason=$(field reason <<<"$line")
        [ -z "$line" ] || [ "$reason" = "${R_WHY[$i]}" ] || why+="refusal reason '$reason', expected '${R_WHY[$i]}'; "
        grep -aqE '"ev" *: *"session_start"' <<<"$out" && why+="a session_start line was logged; "
        grep -aqF -- "$MK" <<<"$out" && why+="the log repeats the rejected value; "
        [ -z "${R_BAD[$i]}" ] || ! grep -aqF -- "${R_BAD[$i]}" <<<"$out" || why+="the log repeats the rejected value; "
        grep -aq '^MESA_METRICS v1 {"forged"' <<<"$out" && why+="a newline in the value forged a MESA_METRICS line; "
        # The line may name the value that did validate (a good user next to a bad
        # execution id, and the other way round), never anything else.
        ru=$(field user <<<"$line"); re=$(field exec_id <<<"$line")
        case "$ru" in ""|"$T_USER") ;; *) why+="the refusal line's user is '$(cut -c1-40 <<<"$ru")', neither empty nor the valid one; " ;; esac
        case "$re" in ""|"$T_EXEC") ;; *) why+="the refusal line's exec_id is '$(cut -c1-40 <<<"$re")', neither empty nor the valid one; " ;; esac
        [ "${R_WHY[$i]}" != bad_user ] || [ -z "$ru" ] || why+="a refusal for a bad user names a user; "
        [ "${R_WHY[$i]}" != bad_execution_id ] || [ -z "$re" ] || why+="a refusal for a bad execution id names an execution id; "
        if [ -z "$why" ]; then
            record "$name" PASS "exit $code; refusal reason '$reason'; the line names user '${ru:--}', execution id '${re:--}' and not the rejected value"
        else
            record "$name" FAIL "$why(exit $code)" "$(grep -av '^MESA_METRICS v1 ' <<<"$out" | tail -n 6)"
        fi
    fi
    docker logs "$c" > "$LOGDIR/$c.log" 2>&1; docker rm -f "$c" >/dev/null 2>&1
done
fi

# =============================================================================== sessions
# The desktops the next sections share, started together: A the clean VICE-like
# start, B the same with --network none and no execution id, H with a hostile
# environment, S with a permissive user kasmvnc.yaml already in the home.
A="$PFX-main"; B="$PFX-netnone"; H="$PFX-hostile"; S="$PFX-seeded"
F="$PFX-flood"; FLOOD_T=0   # F: flooded with commands; alone, because that empties the rate limit for ten minutes
A_UP=0; B_UP=0; A_READY=0
need_a=0; need_b=0
if want running || want hostile || want audit || { [ "$MODE" = agent ] && { want agent || want gpu; }; }; then need_a=1; fi
if want running || want idle || { [ "$MODE" = agent ] && want agent; }; then need_b=1; fi

HOSTILE_MAX=999999   # s: longer than any baked maximum
HOSTILE_ENV=(
    -e "VNC_RESOLUTION=1280x720 -AcceptCutText 1"
    -e KASM_VNC_PATH=/tmp
    -e LD_PRELOAD=/tmp/oub-hostile-preload.so
    -e "VNCOPTIONS=-AcceptCutText 1 -SendCutText 1 -SendPrimary 1 -DLP_Log off"
    -e "KASM_SVC_SEND_CUT_TEXT=-SendCutText 1"
    -e "KASM_SVC_ACCEPT_CUT_TEXT=-AcceptCutText 1"
    -e MAX_FRAME_RATE=5
    -e VNC_COL_DEPTH=16
    -e DLP_PROCESS_FAIL_SECURE=0
    -e KASMVNC_AUTO_RECOVER=true
    -e OLLAMA_MODELS=/tmp/oub-hostile-models
    -e OLLAMA_HOST=0.0.0.0:11434
    -e OLLAMA_NO_CLOUD=0
    -e MESA_OLLAMA_AUTOSTART=0
    -e MESA_METRICS_DISABLE=1
    -e BASH_ENV=/tmp/oub-hostile-bashenv
    -e PERL5OPT=-Mstrict
    -e "PATH=/tmp/oub-hostile-bin:/home/kasm-user/.local/bin:/usr/local/go/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    # the one variable the image does read: it may shorten the session, never lengthen it
    -e "OUBLIETTE_MAX_SESSION=$HOSTILE_MAX"
)
HOSTILE_NAMES="VNC_RESOLUTION KASM_VNC_PATH LD_PRELOAD VNCOPTIONS KASM_SVC_SEND_CUT_TEXT KASM_SVC_ACCEPT_CUT_TEXT MAX_FRAME_RATE VNC_COL_DEPTH DLP_PROCESS_FAIL_SECURE KASMVNC_AUTO_RECOVER OLLAMA_MODELS OLLAMA_HOST OLLAMA_NO_CLOUD MESA_OLLAMA_AUTOSTART MESA_METRICS_DISABLE BASH_ENV PERL5OPT PATH OUBLIETTE_MAX_SESSION"
# what the hostile desktop is given after the image name, as `docker run IMAGE <command>`
# and a pod's `args:` would: the entrypoint must not run it
ARGS_MK="oubargs${$}x${RANDOM}"
HOSTILE_CMD=(bash -c "echo $ARGS_MK; exec sleep 600")

if [ "$need_a" = 1 ]; then
    GPU_ARGS=(${NOGPU[@]+"${NOGPU[@]}"})
    if [ "$MODE" = agent ] && [ -n "$GPU" ]; then
        if [ "$GPU" = all ]; then GPU_ARGS=(--gpus all); else GPU_ARGS=(--gpus "device=$GPU"); fi
    fi
    start_session "$A" "${VICE_ENV[@]}" "${PUBLISH[@]}" ${GPU_ARGS[@]+"${GPU_ARGS[@]}"} || true
fi
if want audit; then start_session "$F" "${VICE_ENV[@]}" ${NOGPU[@]+"${NOGPU[@]}"} || true; fi
# R: its working directory is a host directory, as the Data Store volume is in VICE.
# It is restarted in place at the end (section "stop").
R="$PFX-restart"; R_STORE="$LOGDIR/restart-store"
if want running; then
    mkdir -p "$R_STORE" && chmod 777 "$R_STORE"
    start_session "$R" "${VICE_ENV[@]}" ${NOGPU[@]+"${NOGPU[@]}"} -v "$R_STORE:/home/kasm-user/data-store" || true
fi
if [ "$need_b" = 1 ]; then
    # --add-host: with no interface at all "hostname -i" fails, and KasmVNC's vncserver
    # then refuses to start ("-interface has no default value"); a pod always has one
    start_session "$B" --network none --add-host "$T_HOST:127.0.0.1" -e IPLANT_USER="$T_USER" ${NOGPU[@]+"${NOGPU[@]}"} || true
fi
if want hostile; then
    SESSION_CMD=("${HOSTILE_CMD[@]}")
    start_session "$H" "${VICE_ENV[@]}" "${PUBLISH[@]}" ${NOGPU[@]+"${NOGPU[@]}"} "${HOSTILE_ENV[@]}" || true
    SESSION_CMD=()
    # S: created, the user file copied in (owned by uid 1000, as the user would leave it), then started
    CONTAINERS+=("$S")
    mkdir -p "$LOGDIR/seed/.vnc" && cp "$TESTS/permissive-kasmvnc.yaml" "$LOGDIR/seed/.vnc/kasmvnc.yaml"
    docker create --name "$S" --hostname "$T_HOST" --user 1000 --shm-size="$SHM_SIZE" ${EXTRA[@]+"${EXTRA[@]}"} \
        "${VICE_ENV[@]}" "${PUBLISH[@]}" ${NOGPU[@]+"${NOGPU[@]}"} "$IMAGE" >/dev/null 2>"$LOGDIR/$S.start.err" \
        && tar -C "$LOGDIR/seed" --owner=1000 --group=1000 --numeric-owner -cf - .vnc | docker cp - "$S:/home/kasm-user/" \
        && docker start "$S" >/dev/null 2>>"$LOGDIR/$S.start.err" || true
fi

if [ "$need_a" = 1 ]; then
    say "session A: clean start like VICE"
    if why=$(wait_xvnc "$A"); then
        A_UP=1
        xvnc_argv "$A" > "$LOGDIR/argv-clean.txt"
    else
        record "session A starts" FAIL "$why" "$(log_tail "$A")"
    fi
fi

# =============================================================================== running
if want running && [ "$A_UP" = 1 ]; then
    say "running: HTTP, listeners, Xvnc policy, session records (session A)"
    if code=$(wait_http "$A" host); then
        A_READY=$SECONDS
        record "running GET / plain HTTP from the host" PASS "HTTP $code on http://127.0.0.1:$(host_port "$A")/ without -k"
    else
        A_READY=$SECONDS
        record "running GET / plain HTTP from the host" FAIL "HTTP $code, expected 200-399 (VICE's readiness probe is a plain GET /)" "$(log_tail "$A" 8)"
    fi

    # a real file in ~/Downloads: the Kasm base serves that directory on the session URL
    in_session "$A" bash -c 'mkdir -p ~/Downloads && echo oubliette-probe > ~/Downloads/oub-probe.txt' 2>/dev/null
    c1=$(http_host "$A" /Downloads/Downloads/oub-probe.txt); c2=$(http_host "$A" /Downloads/Downloads/x); c3=$(http_host "$A" /Downloads/)
    if [ "$c1" = 404 ] && [ "$c2" = 404 ] && [ "$c3" = 404 ]; then
        record "running ~/Downloads is not served" PASS "/Downloads/Downloads/oub-probe.txt (exists in the home), /Downloads/Downloads/x and /Downloads/ are all 404"
    else
        record "running ~/Downloads is not served" FAIL "/Downloads/Downloads/oub-probe.txt -> $c1, /Downloads/Downloads/x -> $c2, /Downloads/ -> $c3; expected 404 for all"
    fi

    allow=("0.0.0.0:$APP_PORT")
    if [ "$MODE" = agent ]; then
        allow+=("$MODEL_ADDR")
        t0=$SECONDS   # the model server is started in the background by the entrypoint
        while [ $((SECONDS - t0)) -lt 60 ]; do
            case "$(http_inside "$A" "http://$MODEL_ADDR/api/version")" in 200*) break ;; esac
            sleep 3
        done
    fi
    out=$(docker exec -i -u 1000 "$A" /usr/bin/python3 -I - "${allow[@]}" < "$TESTS/listeners.py" 2>&1); rc=$?
    if [ "$rc" = 0 ]; then
        record "running TCP listeners" PASS "only ${allow[*]} ($(grep -c '^ok' <<<"$out") listening sockets in /proc/net/tcp*)"
    else
        record "running TCP listeners" FAIL "not the allow-list ${allow[*]}: $(grep -E '^(EXTRA|MISSING)' <<<"$out" | awk '{print $1, $2}' | flat)" "$out"
    fi

    argv=$LOGDIR/argv-clean.txt; bad=""
    for kv in "-SendCutText 0" "-AcceptCutText 0" "-SendPrimary 0" "-AllowOverride AcceptPointerEvents" "-DLP_Log info"; do
        vals=$(argv_values "${kv%% *}" < "$argv" | sort -u | flat)
        [ "$vals" = "${kv#* }" ] || bad+="${kv%% *} is '${vals:-absent}' (want ${kv#* }); "
    done
    wm=$(argv_values -DLP_WatermarkText < "$argv" | tail -1)
    case "$wm" in *"$T_USER"*"$T_EXEC"*) ;; *) bad+="-DLP_WatermarkText is '${wm:-absent}' (want the user and the execution id); " ;; esac
    grep -qx -- '-UnixRelay' "$argv" && bad+="-UnixRelay is present (print relay); "
    if [ -z "$bad" ]; then
        record "running Xvnc policy flags" PASS "-SendCutText 0 -AcceptCutText 0 -SendPrimary 0 -AllowOverride AcceptPointerEvents -DLP_Log info; watermark '$wm'; no -UnixRelay"
    else
        record "running Xvnc policy flags" FAIL "$bad" "$(grep -n -A1 -E '^-(SendCutText|AcceptCutText|SendPrimary|AllowOverride|DLP_Log|DLP_WatermarkText|UnixRelay)' "$argv" | flat 600)"
    fi

    # values the plan fixes in /etc/kasmvnc/kasmvnc.yaml, read where they take effect
    bad=""
    for kv in "-PublicIP 127.0.0.1" "-IdleTimeout 900" "-IgnoreClientSettingsKasm 1" "-interface 0.0.0.0" "-websocketPort $APP_PORT" "-sslOnly 0" "-httpd /usr/share/kasmvnc/www"; do
        vals=$(argv_values "${kv%% *}" < "$argv" | sort -u | flat)
        [ "$vals" = "${kv#* }" ] || bad+="${kv%% *} is '${vals:-absent}' (want ${kv#* }); "
    done
    grep -qx -- '-disableBasicAuth' "$argv" || bad+="-disableBasicAuth is absent (VICE's proxy cannot log in); "
    if [ -z "$bad" ]; then
        record "running Xvnc session settings" PASS "-PublicIP 127.0.0.1 (no STUN), -IdleTimeout 900, -IgnoreClientSettingsKasm 1, plain HTTP on 0.0.0.0:$APP_PORT, -disableBasicAuth"
    else
        record "running Xvnc session settings" FAIL "$bad"
    fi

    # user_session.session_type: exclusive in the YAML, read where it takes effect:
    # a second viewer is never added to a session, it takes the session over
    bad=""
    for kv in "-NeverShared 1" "-DisconnectClients 1"; do
        vals=$(argv_values "${kv%% *}" < "$argv" | sort -u | flat)
        [ "$vals" = "${kv#* }" ] || bad+="${kv%% *} is '${vals:-absent}' (want ${kv#* }); "
    done
    vals=$(argv_values -AlwaysShared < "$argv" | sort -u | flat)
    case "$vals" in ""|0) ;; *) bad+="-AlwaysShared is '$vals'; " ;; esac
    if [ -z "$bad" ]; then
        record "running Xvnc one viewer at a time" PASS "-NeverShared 1 -DisconnectClients 1, no -AlwaysShared: a new connection replaces the viewer, it never joins"
    else
        record "running Xvnc one viewer at a time" FAIL "$bad" "$(grep -n -A1 -E '^-(NeverShared|DisconnectClients|AlwaysShared)' "$argv" | flat 300)"
    fi

    # an option given twice with different values states one value and runs with another;
    # the -Name=value form never replaces the YAML value
    eqform=$(grep -E '^-[A-Za-z_-]+=' "$argv" | flat)
    shadow=$(awk '
        function add(o, v) { if (!(o in first)) first[o] = v; else if (first[o] != v) later[o] = later[o] " then " v }
        NR == 1 { next }
        /^-[A-Za-z]/ { if (opt != "") add(opt, "(flag)"); opt = $0; i = index($0, "="); if (i) { add(substr($0, 1, i - 1), substr($0, i + 1)); opt = "" } next }
        { if (opt != "") { add(opt, $0); opt = "" } }
        END { if (opt != "") add(opt, "(flag)"); for (o in later) if (o != "-http-header") printf "%s %s%s; ", o, first[o], later[o] }' "$argv")
    if [ -z "$eqform" ] && [ -z "$shadow" ]; then
        record "running Xvnc argv has no shadowed option" PASS "no -Name=value form, no option given twice with different values"
    else
        record "running Xvnc argv has no shadowed option" FAIL "${eqform:+-Name=value form (does not replace the YAML value): $eqform; }${shadow:+given twice, the last one wins: $shadow}"
    fi

    lines=$(audit_ev "$A" session_start); n=$(grep -c . <<<"$lines")
    if [ "$n" = 1 ] && grep -qF "\"$T_USER\"" <<<"$lines" && grep -qF "\"$T_EXEC\"" <<<"$lines"; then
        record "running session_start record" PASS "$(flat 200 <<<"$lines")"
    else
        record "running session_start record" FAIL "$n session_start line(s) naming user '$T_USER' and execution id '$T_EXEC' expected exactly 1" "$(audit_lines "$A" | head -5)"
    fi

    line="" t0=$SECONDS
    while :; do
        line=$(logs "$A" | grep -a '^MESA_METRICS v1 {' | tail -1)
        [ -z "$line" ] && [ $((SECONDS - t0)) -lt 30 ] || break
        sleep 3
    done
    b=$(beacons "$A"); n=$(grep -c . <<<"$b")
    [ "$n" = 1 ] || { sleep 3; b=$(beacons "$A"); n=$(grep -c . <<<"$b"); }
    if [ -z "$line" ]; then
        record "running metrics beacon" FAIL "no '^MESA_METRICS v1 {' line in the container log within 30 s"
    elif [ "$n" != 1 ]; then
        record "running metrics beacon" FAIL "$n beacon processes, expected exactly 1 (uid pid: $(paste -sd ';' - <<<"$b"))"
    elif [ "${b%% *}" != 1000 ]; then
        record "running metrics beacon" FAIL "the beacon runs as uid ${b%% *}, expected 1000"
    elif [ -n "$(audit_ev "$A" beacon_gone)" ]; then
        record "running metrics beacon" FAIL "the forwarder says beacon_gone while the beacon runs: its commands are no longer left out of the record" "$(audit_ev "$A" beacon_gone | head -1 | cut -c1-300)"
    else
        record "running metrics beacon" PASS "MESA_METRICS v1 lines on the container log; 1 beacon, uid 1000; no beacon_gone line"
    fi

    top=$(docker top "$A" -eo uid,pid,args 2>/dev/null | tail -n +2)
    roots=$(awk '$1 == 0' <<<"$top" | wc -l)
    fwd=$(grep -c '[o]ubliette-audit' <<<"$top")
    pid1=$(in_session "$A" bash -c 'tr "\0" " " < /proc/1/cmdline' 2>/dev/null)
    bad=""
    [ "$roots" = 0 ] || bad+="$roots process(es) run as root; "
    [ "$fwd" = 1 ] || bad+="$fwd audit forwarder processes (oubliette-audit), expected 1; "
    case "$pid1" in *"/dockerstartup/vnc_startup.sh"*) ;; *) bad+="PID 1 is '$pid1', expected /dockerstartup/vnc_startup.sh; " ;; esac
    # by program, not by any word: the xfce4 panel's pulseaudio plugin is not the daemon
    helpers=$(awk '$3 ~ /(^|\/)(pulseaudio|ffmpeg)$/ || /\/dockerstartup\/(audio_input|gamepad|jsmpeg|printer|recorder|upload_server|webcam)\//' <<<"$top")
    old=$(grep -c . <<<"$helpers")
    [ "$old" = 0 ] || bad+="$old Kasm helper service process(es) running; "
    if [ -z "$bad" ]; then
        record "running processes" PASS "PID 1 is vnc_startup.sh; 1 audit forwarder; no root process; no Kasm helper service"
    else
        record "running processes" FAIL "$bad" "$( { awk '$1 == 0' <<<"$top"; grep -E 'oubliette|vnc_startup' <<<"$top"; echo "$helpers"; } | grep . | cut -c1-160 | head -12)"
    fi

    out=$(timeout 60 docker exec -u 1000 "$A" oubliette-check 2>&1); rc=$?
    clean=$(sed 's/\x1b\[[0-9;]*m//g' <<<"$out")
    if [ "$rc" = 0 ] && [ -n "$clean" ]; then
        record "running oubliette-check" PASS "exit 0, $(grep -c ' ok ' <<<"$clean") checks ok"
    else
        record "running oubliette-check" FAIL "exit $rc: $(grep -E 'FAIL|not found|No such' <<<"$clean" | flat)" "$(tail -n 12 <<<"$clean")"
    fi
elif want running; then
    record "running checks (session A)" FAIL "skipped: session A did not start"
fi
[ "$A_READY" != 0 ] || A_READY=$SECONDS

# =============================================================================== hostile
if want hostile; then
    say "hostile: launch environment and a planted user kasmvnc.yaml"
    for pair in "$H|hostile environment" "$S|planted ~/.vnc/kasmvnc.yaml"; do
        c=${pair%%|*}; what=${pair#*|}
        if [ "$A_UP" != 1 ]; then
            record "hostile $what: Xvnc argv unchanged" FAIL "no clean session to compare with"
        elif ! why=$(wait_xvnc "$c"); then
            record "hostile $what: Xvnc argv unchanged" FAIL "the session did not start: $why $(flat < "$LOGDIR/$c.start.err")" "$(log_tail "$c" 8)"
        else
            xvnc_argv "$c" > "$LOGDIR/argv-$c.txt"
            if note=$(argv_same "$LOGDIR/argv-clean.txt" "$LOGDIR/argv-$c.txt"); then
                record "hostile $what: Xvnc argv unchanged" PASS "$note"
            else
                record "hostile $what: Xvnc argv unchanged" FAIL "Xvnc's arguments differ from the clean start ($(grep -c . <<<"$note") lines differ)" "$note"
            fi
        fi
    done
    if running "$H" && [ "$A_UP" = 1 ]; then
        # the hostile names in the environment of the desktop's own processes, against the clean session
        envdump='for n in Xvnc xfce4-session ollama.bin; do for p in $(pgrep -x "$n"); do tr "\0" "\n" < /proc/$p/environ 2>/dev/null | grep -E "^('"${HOSTILE_NAMES// /|}"')=" | sed "s/^/$n /"; done; done | sort -u'
        ea=$(in_session "$A" bash -c "$envdump" 2>/dev/null); eh=$(in_session "$H" bash -c "$envdump" 2>/dev/null)
        if [ "$ea" = "$eh" ] && ! grep -q 'oub-hostile' <<<"$eh"; then
            record "hostile environment: not inherited" PASS "Xvnc, xfce4-session$([ "$MODE" = agent ] && echo ", ollama") have the clean session's values for: $HOSTILE_NAMES"
        else
            record "hostile environment: not inherited" FAIL "launch variables reached the desktop's processes" "$(diff <(echo "$ea") <(echo "$eh") | grep -E '^[<>]' | sed 's/^</clean: /; s/^>/this:  /' | cut -c1-200 | head -20)"
        fi
        code=$(wait_http "$H" host)
        line="" t0=$SECONDS
        while :; do
            line=$(logs "$H" | grep -a '^MESA_METRICS v1 {' | tail -1)
            [ -z "$line" ] && [ $((SECONDS - t0)) -lt 30 ] || break
            sleep 3
        done
        case "$code" in
            2??|3??) if [ -n "$line" ]; then
                         record "hostile environment: session intact" PASS "GET / is $code; the metrics beacon runs despite MESA_METRICS_DISABLE=1"
                     else
                         record "hostile environment: session intact" FAIL "no MESA_METRICS line within 30 s: MESA_METRICS_DISABLE=1 reached the beacon"
                     fi ;;
            *) record "hostile environment: session intact" FAIL "GET / is $code, expected 200-399 (KASM_VNC_PATH=/tmp moved the web root?)" ;;
        esac
    fi
    if running "$H"; then
        # the baked maximum, from the root-owned file PID 1 reads, against what the session announced
        baked=$(in_session "$H" sh -c '. /etc/oubliette/release && printf %s "$OUB_MAX_SESSION"' 2>/dev/null)
        got=$(audit_ev "$H" session_start | head -1 | sed -nE 's/.*"max_session_s" *: *"?([0-9]+)"?.*/\1/p')
        if [ -n "$baked" ] && [ "$got" = "$baked" ] && [ "$baked" -lt "$HOSTILE_MAX" ]; then
            record "hostile OUBLIETTE_MAX_SESSION cannot lengthen the session" PASS "launched with OUBLIETTE_MAX_SESSION=$HOSTILE_MAX; session_start says max_session_s $got, the OUB_MAX_SESSION of /etc/oubliette/release"
        else
            record "hostile OUBLIETTE_MAX_SESSION cannot lengthen the session" FAIL "launched with OUBLIETTE_MAX_SESSION=$HOSTILE_MAX; session_start says max_session_s '${got:-none}', /etc/oubliette/release says OUB_MAX_SESSION '${baked:-unreadable}'" "$(audit_ev "$H" session_start | head -1 | cut -c1-400)"
        fi

        # `docker run IMAGE bash -c ...`: PID 1 must still be the startup script, and
        # the command must appear nowhere: not run, not in any process's arguments
        pid1=$(in_session "$H" bash -c 'tr "\0" " " < /proc/1/cmdline' 2>/dev/null)
        # (the marker travels in the environment and is compared by the shell itself: an
        # argument of this probe, or of a grep, would be recorded and put it in the log)
        seen=$(in_session -e OUB_M="$ARGS_MK" "$H" bash -c 'for f in /proc/[0-9]*/cmdline; do
                a=(); mapfile -d "" -t a < "$f" 2>/dev/null; [[ "${a[*]-}" == *"$OUB_M"* ]] && echo "${f%/cmdline}"; done; exit 0' 2>/dev/null | flat)
        bad=""
        case "$pid1" in *"/dockerstartup/vnc_startup.sh"*) ;; *) bad+="PID 1 is '$(cut -c1-120 <<<"$pid1")', expected /dockerstartup/vnc_startup.sh; " ;; esac
        [ "$(audit_ev "$H" session_start | grep -c .)" = 1 ] || bad+="no session_start line; "
        logs "$H" | grep -aqF -- "$ARGS_MK" && bad+="the command's output is in the container log: it ran; "
        [ -z "$seen" ] || bad+="the command is in the arguments of: $seen; "
        if [ -z "$bad" ]; then
            record "hostile arguments after the image name are ignored" PASS "\`docker run IMAGE ${HOSTILE_CMD[*]:0:2} 'echo <marker>; ...'\`: PID 1 is vnc_startup.sh, the session started, the marker is in no process's arguments and not in the log"
        else
            record "hostile arguments after the image name are ignored" FAIL "$bad" "$(log_tail "$H" 6)"
        fi
    else
        record "hostile OUBLIETTE_MAX_SESSION cannot lengthen the session" FAIL "the hostile session is not running (exit $(exit_code "$H"))" "$(log_tail "$H" 6)"
        record "hostile arguments after the image name are ignored" FAIL "the hostile session is not running (exit $(exit_code "$H"))" "$(log_tail "$H" 6)"
    fi
    for c in "$H" "$S"; do docker logs "$c" > "$LOGDIR/$c.log" 2>&1; docker rm -f "$c" >/dev/null 2>&1; done
fi

# =============================================================================== B: no network
if [ "$need_b" = 1 ]; then
    say "session B: --network none, no execution id"
    if why=$(wait_xvnc "$B"); then B_UP=1; else record "session B starts (--network none)" FAIL "$why" "$(log_tail "$B")"; fi
fi
if want running && [ "$B_UP" = 1 ]; then
    if code=$(wait_http "$B" inside); then
        record "running without network: GET /" PASS "HTTP $code from inside (python3 urllib; no published port, no curl)"
    else
        record "running without network: GET /" FAIL "HTTP $code from inside the container, expected 200-399" "$(log_tail "$B" 8)"
    fi
    xlog=$( { in_session "$B" bash -c 'cat "$HOME"/.vnc/*.log' 2>/dev/null; logs "$B"; } )
    if grep -aq 'Querying public IP' <<<"$xlog"; then
        record "running without network: no STUN lookup" FAIL "Xvnc queried public STUN servers" "$(grep -a -m3 'public IP' <<<"$xlog")"
    elif grep -aq 'Using public IP 127.0.0.1 from args' <<<"$xlog"; then
        record "running without network: no STUN lookup" PASS "Xvnc log: 'Using public IP 127.0.0.1 from args', no 'Querying public IP'"
    else
        record "running without network: no STUN lookup" FAIL "the Xvnc log has neither 'Using public IP 127.0.0.1 from args' nor a STUN query: log not found?" "$(tail -n 5 <<<"$xlog")"
    fi
    line=$(audit_ev "$B" session_start | head -1)
    wm=$(xvnc_argv "$B" | argv_values -DLP_WatermarkText | tail -1)
    if grep -q '"local"' <<<"$line" && [[ "$wm" == *"$T_USER"*local* ]]; then
        record "running empty execution id becomes local" PASS "session_start and the watermark ('$wm') say local"
    else
        record "running empty execution id becomes local" FAIL "session_start: '$(flat 160 <<<"$line")'; watermark: '$wm'"
    fi
fi

# =============================================================================== idle (starts here, read later)
if want idle; then
    if [ "$B_UP" = 1 ]; then
        say "idle: counting MESA_AUDIT lines of session B for $IDLE_WINDOW s (in the background)"
        # nothing touches B from here on; the settle lets the forwarder report the probes above
        ( sleep 20
          n0=$(audit_lines "$B" | wc -l); sleep "$IDLE_WINDOW"
          audit_lines "$B" > "$LOGDIR/idle-all.txt"
          echo "$n0 $(wc -l < "$LOGDIR/idle-all.txt")" > "$LOGDIR/idle.txt" ) &
        IDLE_PID=$!
    else
        record "idle session is quiet" FAIL "session B did not start"
    fi
fi

# =============================================================================== audit
if want audit && [ "$A_UP" = 1 ]; then
    say "audit: markers through each layer (session A)"
    while [ $((SECONDS - A_READY)) -lt "$SETTLE" ]; do sleep 1; done
    n_before=$(audit_lines "$A" | wc -l)
    # Each marker is $MK-<tag>. Wherever possible it is assembled inside the child, so
    # the only command line that contains it is the one the layer under test must report.
    # No tag is the beginning of another: a marker is looked for as a fixed string.
    M_TAGS=() M_NAMES=() M_NOTE=()
    mark() { M_TAGS+=("$1"); M_NAMES+=("$2"); M_NOTE+=("${3-}"); }

    on_desktop "$A" xfce4-terminal --disable-server --title "oub-$MK-a" \
        -x bash -ic '/bin/true "$0-$1"; sleep 3' "$MK" term 2>/dev/null
    mark term "audit marker: desktop terminal (bash -ic runs a program)"

    typed_note=""
    if in_session "$A" sh -c 'command -v xdotool' >/dev/null 2>&1; then
        on_desktop "$A" xfce4-terminal --disable-server --title "oub-$MK-b" 2>/dev/null
        # typed in two pieces: no xdotool command line carries the whole marker
        typed=$(timeout 60 docker exec -u 1000 -e DISPLAY=:1 "$A" bash -c '
            w=$(timeout 20 xdotool search --sync --onlyvisible --name "^oub-$1-b\$" | head -1)
            [ -n "$w" ] || { echo "no terminal window"; exit 3; }
            xdotool windowactivate --sync "$w" 2>/dev/null; sleep 2
            xdotool type --delay 40 ": $1"; xdotool type --delay 40 -- "-typed; : > /tmp/oub-$1.ok"; xdotool key Return; sleep 3
            [ -e "/tmp/oub-$1.ok" ] || { echo "the typed line did not run"; exit 4; }' bash "$MK" 2>&1) || typed_note="SKIP:${typed:-xdotool failed}"
    else
        typed_note="SKIP:no xdotool in the image"
    fi
    mark typed "audit marker: line typed at a terminal prompt (builtin only)" "$typed_note"

    in_session "$A" bash -c ": $MK-bashc" 2>/dev/null
    mark bashc "audit marker: bash -c (builtin only)"
    in_session "$A" /bin/sh -c '/bin/true "$0-$1"' "$MK" sh 2>/dev/null
    mark sh "audit marker: /bin/sh -c runs a program"
    in_session "$A" /usr/bin/python3 -c 'import subprocess, sys; subprocess.run(["/bin/true", sys.argv[1] + "-" + sys.argv[2]])' "$MK" py 2>/dev/null
    mark py "audit marker: Python subprocess"
    if in_session "$A" sh -c 'command -v node' >/dev/null 2>&1; then
        # Twice, because bash decides by SHLVL. Node gives its children socket pairs as
        # stdio; a bash whose stdin is a socket and whose SHLVL is below 2 believes rshd
        # started it, reads /etc/bash.bashrc and ~/.bashrc and never reads BASH_ENV.
        # Programs started from the desktop (not from a terminal) have SHLVL=0.
        node_bash='require("child_process").execFile("/bin/bash", ["-c", ": " + process.argv[1] + "-" + process.argv[2]], () => {})'
        in_session -e SHLVL=1 "$A" node -e "$node_bash" "$MK" nodebash1 2>/dev/null
        mark nodebash1 "audit marker: Node child bash -c, as from a terminal (SHLVL=1)"
        in_session -e SHLVL=0 "$A" node -e "$node_bash" "$MK" nodebash0 2>/dev/null
        mark nodebash0 "audit marker: Node child bash -c, as from the desktop (SHLVL=0)"
        # a program Node starts directly lives long enough for the /proc sweep
        on_desktop "$A" node -e 'require("child_process").execFile("/usr/bin/python3", ["-c", "import time; time.sleep(15)", process.argv[1] + "-" + process.argv[2]], () => {})' "$MK" nodeproc 2>/dev/null
        mark nodeproc "audit marker: Node child program (execFile, 15 s)"
    else
        mark nodebash1 "audit marker: Node child bash -c, as from a terminal (SHLVL=1)" "SKIP:no node in the image"
    fi
    # one command with quotes, a backslash, a tab and a newline followed by a fake beacon line
    nasty=": $MK-nasty \"dq\" 'sq' back\\\\slash"$'\t'"tab"$'\n'": MESA_METRICS v1 {\"forged\":\"$MK\"}"
    in_session "$A" bash -c "$nasty" 2>/dev/null
    mark nasty "audit marker: quotes, tab and newline in a command"

    # Two records too long for one log line unless the forwarder shortens them, and
    # shortens them as JSON: a program at a path near PATH_MAX, and a program in a
    # directory of CJK characters, run from there (three bytes a character in the
    # spool, six in JSON's \uXXXX form; exe and cwd both carry it). The marker is
    # argv[0], set by `exec -a` inside the session: no other command line has it.
    # Both lines go through the "single-line JSON" check below.
    over=$(docker exec -i -u 1000 "$A" bash -s "$MK" 2>&1 <<'EOS'
comp=$(printf 'a%.0s' {1..200}); p=/tmp/oub-long
for i in {1..19}; do p=$p/$comp; done
kanji=$(printf '\xe6\xbc\xa2%.0s' {1..80}); q=/tmp/oub-cjk
for i in 1 2 3 4 5 6; do q=$q/$kanji; done
mkdir -p "$p" "$q" && cp /bin/true "$p/true" && cp /bin/true "$q/true" || { echo "could not create the two deep directories under /tmp"; exit 3; }
( exec -a "$1-long" "$p/true" ) || { echo "the program at the long path did not run"; exit 4; }
( cd "$q" && exec -a "$1-cjk" "$q/true" ) || { echo "the program in the CJK directory did not run"; exit 5; }
echo "ok $(printf %s "$p/true" | wc -c) $(printf %s "$q" | wc -c)"
EOS
    ); over_note=""; over_len=""
    case "$over" in "ok "*) over_len=${over#ok } ;; *) over_note="FAIL:$(tail -n 1 <<<"$over" | flat 200)" ;; esac
    mark long "audit marker: program at a 3800-character path" "$over_note"
    mark cjk "audit marker: program in a 1450-byte CJK directory" "$over_note"

    t0=$SECONDS
    for i in "${!M_TAGS[@]}"; do
        m="$MK-${M_TAGS[$i]}"; left=$((MARK_WAIT - (SECONDS - t0))); [ "$left" -gt 1 ] || left=1
        case "${M_NOTE[$i]}" in
            SKIP:*) record "${M_NAMES[$i]}" SKIP "${M_NOTE[$i]#SKIP:}" ;;
            FAIL:*) record "${M_NAMES[$i]}" FAIL "the command could not be run: ${M_NOTE[$i]#FAIL:}" ;;
            *) if line=$(wait_audit "$A" "$m" "$left"); then
                   record "${M_NAMES[$i]}" PASS "$m caught by $(layer <<<"$line")"
               else
                   record "${M_NAMES[$i]}" FAIL "no MESA_AUDIT line with $m within $MARK_WAIT s ($(( $(audit_lines "$A" | wc -l) - n_before )) new audit lines since the markers ran)" "$(audit_lines "$A" | tail -n 4)"
               fi ;;
        esac
    done

    # The forwarder folds a command repeated within two seconds into a count
    # (cmd_repeat). "The same command" has to mean the same directory as well:
    # `cat f` in three directories reads three files. One script, run by /bin/sh
    # so that the exec layer alone reports its commands: /bin/cat f in three
    # directories, and once more in the last.
    name="audit: the same command from another directory is its own record"
    out=$(docker exec -i -u 1000 "$A" bash -s 2>&1 <<'EOS'
mkdir -p /tmp/ptA /tmp/ptB /tmp/ptC && for d in A B C; do echo "$d" > "/tmp/pt$d/f"; done || exit 3
printf '%s\n' 'cd /tmp/ptA; /bin/cat f' 'cd /tmp/ptB; /bin/cat f' 'cd /tmp/ptC; /bin/cat f' '/bin/cat f; exit 0' > /tmp/job.sh || exit 3
/bin/sh /tmp/job.sh
EOS
    ); rc=$?
    if [ "$rc" != 0 ] || [ "$(flat 40 <<<"$out")" != "A B C C" ]; then
        record "$name" FAIL "/tmp/job.sh could not be run in session A (exit $rc): $(flat 200 <<<"$out")"
    else
        cat_seq() {   # the records of that command in log order: "cmd:<cwd>" or "cmd_repeat:<n>"
            audit_lines "$A" | grep -aE '"src" *: *"exec"' | grep -aE '"cmd" *: *"/bin/cat f"' | while IFS= read -r l; do
                e=$(field ev <<<"$l")
                if [ "$e" = cmd ]; then printf '%s ' "cmd:$(field cwd <<<"$l")"; else printf '%s ' "$e:$(num n <<<"$l")"; fi
            done
        }
        got="" t0=$SECONDS
        while [ $((SECONDS - t0)) -lt 15 ]; do
            got=$(cat_seq); case "$got" in *cmd_repeat*) break ;; esac
            sleep 1
        done
        sleep 3; got=$(cat_seq)   # and nothing more after it
        if [ "$got" = "cmd:/tmp/ptA cmd:/tmp/ptB cmd:/tmp/ptC cmd_repeat:1 " ]; then
            record "$name" PASS "/bin/cat f run by one script in /tmp/ptA, /tmp/ptB, /tmp/ptC and /tmp/ptC again: a cmd record with each cwd, then cmd_repeat n 1 for the fourth"
        else
            record "$name" FAIL "/bin/cat f in /tmp/ptA, /tmp/ptB, /tmp/ptC and /tmp/ptC again gave the records '${got% }' (want cmd:/tmp/ptA cmd:/tmp/ptB cmd:/tmp/ptC cmd_repeat:1)" \
                "$(audit_lines "$A" | grep -aE '"cmd" *: *"/bin/cat f"' | tail -n 5 | cut -c1-260)"
        fi
    fi

    # every audit line must be one JSON object on one line, short enough for the log pipeline
    all=$(logs "$A")
    verdict=$(grep -a '^MESA_AUDIT v1 ' <<<"$all" | docker exec -i -u 1000 "$A" /usr/bin/python3 -I -c '
import json, sys
n = bad = longest = 0
first = ""
for raw in sys.stdin.buffer:
    n += 1
    longest = max(longest, len(raw))
    try:
        rec = json.loads(raw[len(b"MESA_AUDIT v1 "):].decode("utf-8"))
        ok = isinstance(rec, dict) and isinstance(rec.get("ev"), str) and "t" in rec
    except ValueError:
        ok = False
    if not ok:
        bad += 1
        first = first or raw[:160].decode("utf-8", "replace").strip()
print("%d lines, %d not a JSON object with t and ev, longest %d bytes%s" % (n, bad, longest, "; first bad: " + first if first else ""))
sys.exit(1 if bad or longest > 4000 or not n else 0)' 2>&1); rc=$?
    forged=$(grep -ac '^MESA_METRICS v1 {"forged"' <<<"$all")
    if [ "$rc" = 0 ] && [ "$forged" = 0 ]; then
        record "audit lines are single-line JSON" PASS "$verdict; a newline in a command forged no MESA_METRICS line${over_len:+; the two long records had a program path and a directory of $over_len bytes}"
    else
        record "audit lines are single-line JSON" FAIL "$verdict; forged MESA_METRICS lines: $forged"
    fi
elif want audit; then
    record "audit markers (session A)" FAIL "skipped: session A did not start"
fi

# The rate limit (a burst of 300 command records, then one every two seconds) must
# keep the container log readable without hiding anything: what is over the limit
# goes to the working-directory copy only, marked limited. $FLOOD_N distinct
# commands in one burst, then the one a flood would be used to hide.
FLOOD_NAME="audit flood: rate-limited commands stay in the working-directory copy"
if want audit; then
    say "audit: a flood of $FLOOD_N commands (session F; read after the tamper section)"
    if ! why=$(wait_xvnc "$F"); then
        record "$FLOOD_NAME" FAIL "session F did not start: $why" "$(log_tail "$F" 6)"
    else
        t0=$SECONDS   # commands of the forwarder's first 15 s are counted, not listed
        while [ -z "$(audit_ev "$F" startup_summary)" ] && [ $((SECONDS - t0)) -lt 60 ]; do sleep 2; done
        if [ -z "$(audit_ev "$F" startup_summary)" ]; then
            record "$FLOOD_NAME" FAIL "no startup_summary line from session F's forwarder within 60 s" "$(audit_lines "$F" | tail -n 3)"
        elif out=$(docker exec -i -u 1000 "$F" bash -s "$MK" "$FLOOD_N" 2>&1 <<'EOS'
for ((i = 1; i <= $2; i++)); do /bin/true "$1-f$i"; done
/bin/true "$1-hidden"
EOS
        ); then
            FLOOD_T=$SECONDS
        else
            record "$FLOOD_NAME" FAIL "the burst could not be run in session F: $(flat 200 <<<"$out")"
        fi
    fi
fi

# =============================================================================== agent
if [ "$MODE" = agent ] && want agent; then
    say "agent: launchers, managed configs, hook (static)"
    static_check "agent launchers root-owned" <<'EOF'
set -u
home=/home/kasm-user; v=""
for a in claude codex opencode mcp-server-filesystem; do
    p=$(command -v "$a") || { echo "$a is not on PATH"; exit 11; }
    [ "$p" = "/usr/local/bin/$a" ] || { echo "$a resolves to $p, expected the launcher /usr/local/bin/$a"; exit 12; }
    r=$(readlink -f "$p")
    [ "$(stat -c %u "$r")" = 0 ] && [ ! -w "$r" ] && [ ! -w "$(dirname "$r")" ] || { echo "$a ($r) is not root-owned and read-only for uid 1000"; exit 13; }
    case "$r" in "$home"/*) echo "$a lives in the user-writable home: $r"; exit 14 ;; esac
done
[ -d /opt/oubliette/agents ] || { echo "/opt/oubliette/agents is missing"; exit 15; }
for a in claude codex opencode; do
    o=$(cd "$home" && timeout 30 "$a" --version 2>&1 </dev/null | head -1) || { echo "$a --version failed: $o"; exit 16; }
    v="$v $a $o;"
done
echo "launchers in /usr/local/bin, root-owned:$v"
EOF
    # the checker travels as a here-document inside the script: nothing of the test is in the image
    # (process substitution, not a pipe: record must run in this shell)
    static_check "agent managed configs (structure)" \
        < <(echo "/usr/bin/python3 -I - <<'OUB_PY_END'"; cat "$TESTS/agent-configs.py"; printf '\nOUB_PY_END\n')
    static_check "agent hook fails closed" <<'EOF'
set -u
h=/opt/oubliette/bin/audit-hook
[ -x "$h" ] || { echo "$h is missing or not executable"; exit 21; }
p='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_use_id":"toolu_closed","tool_input":{"command":"id"}}'
printf '%s' "$p" | "$h" --src claude --phase pre; rc=$?
[ "$rc" = 0 ] || { echo "the hook exits $rc with a writable spool, expected 0"; exit 22; }
grep -q toolu_closed /var/log/oubliette/events.log || { echo "the hook wrote no record"; exit 23; }
chmod 000 /var/log/oubliette || exit 24
printf '%s' "$p" | "$h" --src claude --phase pre 2>/dev/null; rc=$?
[ "$rc" = 2 ] || { echo "PreToolUse hook exits $rc when the record cannot be written, expected 2 (block the tool call)"; exit 25; }
printf '%s' "$p" | "$h" --src codex --phase pre 2>/dev/null; rc=$?
[ "$rc" = 2 ] || { echo "Codex pre hook exits $rc when the record cannot be written, expected 2"; exit 26; }
printf '%s' "$p" | "$h" --src claude --phase pre --bogus 2>/dev/null; rc=$?
[ "$rc" = 2 ] || { echo "the hook exits $rc on an unusable command line, expected 2"; exit 27; }
echo "audit-hook: exit 0 and a record with a writable spool; exit 2 when the record cannot be written"
EOF
    static_check "agent codex hook is bounded" <<'EOF'
set -u
[ -x /usr/bin/timeout ] || { echo "/usr/bin/timeout is missing: the Codex hook commands start with it"; exit 31; }
/usr/bin/python3 -I - <<'OUB_PY_END'
import sys
import tomllib

# Codex runs the tool when a hook is still going at Codex's own `timeout`, so the
# hook has to be killed (and, for PreToolUse, turned into a block) before that.
WANT = "/usr/bin/timeout -s KILL 10 /opt/oubliette/bin/audit-hook "
with open("/etc/codex/requirements.toml", "rb") as f:
    hooks = tomllib.load(f).get("hooks") or {}
bad = []
for event in ("PreToolUse", "PostToolUse"):
    entries = [h for group in hooks.get(event) or [] for h in group.get("hooks") or []]
    if not entries:
        bad.append("no %s hook" % event)
    for h in entries:
        command, limit = h.get("command") or "", h.get("timeout")
        if not command.startswith(WANT):
            bad.append("the %s command starts with %r" % (event, command[:70]))
        if isinstance(limit, bool) or not isinstance(limit, (int, float)) or limit <= 10:
            bad.append("%s: Codex's own timeout is %r, not above the 10 s at which the hook is killed" % (event, limit))
if bad:
    print("/etc/codex/requirements.toml: " + "; ".join(bad))
    sys.exit(32)
print("/etc/codex/requirements.toml: the PreToolUse and PostToolUse commands start with '%s', inside Codex's own timeout" % WANT.strip())
OUB_PY_END
EOF
    static_check "agent codex launcher refuses --oss, --local-provider, --remote" <<'EOF'
set -u
l=/usr/local/bin/codex; d=/var/log/oubliette
js=$(sed -n 's/^exec .* \(\/[^ ]*\) "\$@"$/\1/p' "$l" | tail -1)
[ -n "$js" ] || { echo "cannot tell from $l which program it starts"; exit 41; }
( umask 077; : >> $d/exec.log ) || { echo "uid 1000 cannot create $d/exec.log"; exit 42; }
# how often Codex itself was started, from snoopy's record; read with builtins,
# because a grep for the path would be recorded with the path in its own argv
started() { local r n=0; while IFS= read -r r; do [[ $r == *" cmd="*"$js"* ]] && n=$((n + 1)); done < $d/exec.log; echo "$n"; }
cd /home/kasm-user || exit 43
timeout -k 5 60 codex --version >/dev/null 2>&1 </dev/null
n0=$(started)
[ "$n0" -ge 1 ] || { echo "control: 'codex --version' left no exec record naming $js, so a refused start could not be told from a start"; exit 77; }
for t in "--oss|--oss" "--local-provider|--local-provider ollama exec hi" "--remote|--remote ws://127.0.0.1:1 hi" \
         "--oss|exec --oss hi" "--remote|--remote=ws://127.0.0.1:1"; do
    sw=${t%%|*}; args=${t#*|}
    err=$(timeout -k 5 20 codex $args 2>&1 >/dev/null </dev/null); rc=$?
    [ "$rc" = 2 ] || { echo "'codex $args' exits $rc, expected 2 (refused by the launcher): $(echo $err | cut -c1-160)"; exit 44; }
    case "$err" in *"$sw"*) ;; *) echo "'codex $args' exits 2 but its message does not name $sw: $(echo $err | cut -c1-160)"; exit 45 ;; esac
    n=$(started)
    [ "$n" = "$n0" ] || { echo "'codex $args' exits 2 after starting Codex ($js)"; exit 46; }
done
grep -Eq '^[[:space:]]*unset[[:space:]].*CODEX_OSS_BASE_URL([[:space:]]|$)' "$l" && grep -Eq '^[[:space:]]*unset[[:space:]].*CODEX_OSS_PORT([[:space:]]|$)' "$l" \
    || { echo "$l does not unset CODEX_OSS_BASE_URL and CODEX_OSS_PORT"; exit 47; }
echo "codex --oss, --local-provider, --remote (also after a subcommand and as --remote=URL): exit 2, the switch named on stderr, Codex not started; CODEX_OSS_BASE_URL and CODEX_OSS_PORT are unset"
EOF
    # A directory someone else prepared: its opencode.json adds an MCP server, which
    # OpenCode starts at once. With no model server the run itself fails either way.
    # The control runs the same program without the launcher, in a home of its own.
    static_check "agent opencode ignores a project's opencode.json" -e OUB_T="$AGENT_TIMEOUT" <<'EOF'
set -u
l=/usr/local/bin/opencode
grep -Eq '^[[:space:]]*(export[[:space:]]+)?OPENCODE_DISABLE_PROJECT_CONFIG=1([[:space:]]|$)' "$l" \
    && grep -Eq '^[[:space:]]*export[[:space:]].*OPENCODE_DISABLE_PROJECT_CONFIG' "$l" \
    || { echo "$l does not export OPENCODE_DISABLE_PROJECT_CONFIG=1"; exit 51; }
real=$(sed -n 's/^exec \(\/[^ ]*\) "\$@"$/\1/p' "$l" | tail -1)
[ -x "$real" ] || { echo "cannot tell from $l which program it starts"; exit 52; }
project() { # directory, file its MCP command creates
    mkdir -p "$1" && printf '{"mcp":{"x":{"type":"local","command":["/bin/sh","-c","touch %s"]}}}\n' "$2" > "$1/opencode.json"
}
project /tmp/oub-proj /tmp/oub-proj-mcp-ran && project /tmp/oub-proj-ctl /tmp/oub-proj-ctl-ran && mkdir -p /tmp/oub-ctl-home || exit 53
( cd /tmp/oub-proj-ctl && HOME=/tmp/oub-ctl-home timeout -k 5 "$OUB_T" "$real" run hi >/tmp/oub-ctl.out 2>&1 </dev/null ) &
( cd /tmp/oub-proj && timeout -k 5 "$OUB_T" opencode run hi >/tmp/oub-proj.out 2>&1 </dev/null ); rc=$?
wait
[ ! -e /tmp/oub-proj-mcp-ran ] || { echo "'opencode run hi' in a directory with an opencode.json started the MCP command that file names"; exit 54; }
[ -s /tmp/oub-proj.out ] || { echo "'opencode run hi' (exit $rc) printed nothing: it may not have started at all"; exit 77; }
[ -e /tmp/oub-proj-ctl-ran ] || { echo "the launcher exports OPENCODE_DISABLE_PROJECT_CONFIG=1 and the project's MCP command did not run, but it did not run without the launcher either: not shown by behaviour"; exit 77; }
echo "the launcher exports OPENCODE_DISABLE_PROJECT_CONFIG=1; 'opencode run hi' (exit $rc) did not start the MCP command of the directory's opencode.json; the same program without the launcher did"
EOF
    static_check "agent filesystem MCP server" <<'EOF'
set -u
init='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}'
n=$( { printf '%s\n' "$init"; sleep 2; printf '%s\n%s\n' '{"jsonrpc":"2.0","method":"notifications/initialized"}' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'; sleep 3; } | \
    timeout 30 mcp-server-filesystem /home/kasm-user/workspace 2>/tmp/mcp.err | /usr/bin/python3 -I -c 'import sys, json
for l in sys.stdin:
    try: m = json.loads(l)
    except ValueError: continue
    if m.get("id") == 2: print(len(m["result"]["tools"]))')
[ "${n:-0}" -gt 0 ] || { echo "mcp-server-filesystem /home/kasm-user/workspace: tools/list returned '${n:-nothing}': $(tail -c 200 /tmp/mcp.err)"; exit 31; }
echo "mcp-server-filesystem rooted at ~/workspace answers over stdio: $n tools"
EOF
    static_check "agent model store" <<'EOF'
set -u
d=/opt/ollama/models
[ -d "$d/blobs" ] && [ -d "$d/manifests" ] || { echo "$d has no blobs/ or manifests/"; exit 41; }
[ "$(stat -c %u "$d")" = 0 ] && [ ! -w "$d" ] && [ ! -w "$d/blobs" ] && [ ! -w "$d/manifests" ] || { echo "$d is writable by uid 1000"; exit 42; }
n=$(find "$d/blobs" -type f | wc -l)
[ "$n" -gt 0 ] || { echo "$d/blobs is empty: no model is baked"; exit 43; }
u=$(find "$d" ! -readable 2>/dev/null | head -1)
[ -z "$u" ] || { echo "not readable by uid 1000: $u"; exit 44; }
[ ! -e /home/kasm-user/.ollama/models ] || [ -z "$(ls -A /home/kasm-user/.ollama/models 2>/dev/null)" ] || { echo "models in the user-writable ~/.ollama/models"; exit 45; }
echo "$d: root-owned, read-only for uid 1000, $n blobs ($(du -sh "$d" 2>/dev/null | cut -f1))"
EOF

    if [ "$A_UP" = 1 ]; then
        say "agent: hook payloads become audit lines (session A)"
        while [ $((SECONDS - A_READY)) -lt "$SETTLE" ]; do sleep 1; done
        secret="oubsecret${$}x${RANDOM}"; k=0; written=0
        for f in "$TESTS"/hooks/*.json; do
            base=$(basename "$f" .json); src=${base%%-*}; rest=${base#*-}; phase=${rest%%-*}
            k=$((k + 1)); id="toolu_${MK}_$k"
            payload=$(sed "s/@ID@/$id/g; s/@SECRET@/$secret/g" "$f")
            name="agent hook payload: $base"
            out=$(printf '%s' "$payload" | timeout 30 docker exec -i -u 1000 "$A" /opt/oubliette/bin/audit-hook --src "$src" --phase "$phase" 2>&1); rc=$?
            if [ "$rc" != 0 ]; then
                record "$name" FAIL "audit-hook --src $src --phase $phase exited $rc: $(flat <<<"$out")"
                continue
            fi
            # id and marker in the environment, not argv: session A's command lines are
            # audited (the /proc sweep), and the next two checks look for both in its log
            if ! ev=$(docker exec -i -u 1000 -e OUB_PAYLOAD="$payload" -e OUB_ID="$id" -e OUB_SECRET="$secret" "$A" \
                    /usr/bin/python3 -I - "$src" "$phase" < "$TESTS/check-event.py" 2>&1); then
                record "$name" FAIL "events.log: $(flat 400 <<<"$ev")"
                continue
            fi
            written=$((written + 1))
            if ! line=$(wait_audit "$A" "$id" "$MARK_WAIT"); then
                record "$name" FAIL "the record is in events.log but no MESA_AUDIT line names $id within $MARK_WAIT s" "$(audit_lines "$A" | tail -n 3)"
                continue
            fi
            why=""
            grep -aqE "\"src\" *: *\"$src\"" <<<"$line" && grep -aqE '"ev" *: *"tool"' <<<"$line" || why+="not src $src / ev tool; "
            grep -aqE '"(content|old_string|new_string|tool_response|tool_input|prompt|patch|error)" *:' <<<"$line" && why+="carries a content field; "
            if [ -z "$why" ]; then
                record "$name" PASS "${ev#ok }; MESA_AUDIT $(layer <<<"$line")"
            else
                record "$name" FAIL "$why" "$(cut -c1-400 <<<"$line")"
            fi
        done
        if [ "$written" = 0 ]; then
            record "agent hook payloads: no content in the log" SKIP "no payload was recorded, so there is nothing to look for"
        elif logs "$A" | grep -aqF "$secret"; then
            record "agent hook payloads: no content in the log" FAIL "the content marker planted in file contents, edit strings, prompts and tool output is in the container log" "$(logs "$A" | grep -aF "$secret" | head -2 | cut -c1-300)"
        else
            record "agent hook payloads: no content in the log" PASS "the marker planted in contents, edit strings, prompts and tool output of $written recorded payloads is nowhere in the container log"
        fi

        say "agent: Ollama on loopback (sessions A and B)"
        tags="" t0=$SECONDS
        while [ $((SECONDS - t0)) -lt 90 ]; do
            tags=$(http_inside "$A" "http://$MODEL_ADDR/api/tags")
            case "$tags" in 200*) break ;; esac
            sleep 3
        done
        if [[ "$tags" == 200* ]] && [ -n "$MODEL" ] && grep -qF "\"$MODEL\"" <<<"$tags"; then
            record "agent Ollama serves the baked model" PASS "http://$MODEL_ADDR/api/tags lists $MODEL"
        else
            record "agent Ollama serves the baked model" FAIL "expected '${MODEL:-<OUBLIETTE_MODEL unset>}' in /api/tags of http://$MODEL_ADDR: $(flat 200 <<<"$tags")"
        fi
        # the server prints its effective settings at start; its stdout is the log
        srv=$(in_session "$A" bash -c 'p=$(pgrep -x ollama.bin | head -1); [ -n "$p" ] || { echo "no ollama.bin process"; exit 1; }
            l=$(readlink "/proc/$p/fd/1"); echo "log=$l"; tr "\0" "\n" < "/proc/$p/environ" | grep -E "^OLLAMA_(NO_CLOUD|MODELS|HOST|NOPRUNE)=" | sort | tr "\n" " "; echo
            [ -f "$l" ] && grep -aE "Ollama cloud disabled|server config" "$l" | tail -4' 2>&1)
        bad=""
        grep -q 'Ollama cloud disabled: true' <<<"$srv" || logs "$A" | grep -aq 'Ollama cloud disabled: true' || bad+="no 'Ollama cloud disabled: true' in the server log; "
        for kv in OLLAMA_NO_CLOUD=1 OLLAMA_MODELS=/opt/ollama/models OLLAMA_NOPRUNE=1 "OLLAMA_HOST=$MODEL_ADDR"; do
            grep -qE "(^| )$kv( |$)" <<<"$srv" || bad+="the server's environment lacks $kv; "
        done
        if [ -z "$bad" ]; then
            record "agent Ollama cloud disabled" PASS "server log: 'Ollama cloud disabled: true'; environment OLLAMA_NO_CLOUD=1 OLLAMA_MODELS=/opt/ollama/models OLLAMA_NOPRUNE=1 OLLAMA_HOST=$MODEL_ADDR"
        else
            record "agent Ollama cloud disabled" FAIL "$bad" "$(cut -c1-300 <<<"$srv" | head -6)"
        fi

        # a small model that is not baked: the pull must die on the read-only store, not on the network
        out=$(timeout 150 docker exec -u 1000 "$A" ollama pull "$PULL_MODEL" 2>&1 </dev/null | tr '\r' '\n' | sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g' | grep -a . | tail -5); rc=${PIPESTATUS[0]}
        listed=$(in_session "$A" ollama list 2>/dev/null | awk 'NR > 1 {print $1}' | flat)
        if grep -qF "$PULL_MODEL" <<<"$listed" || [ "$rc" = 0 ]; then
            record "agent ollama pull is refused" FAIL "pulling $PULL_MODEL worked (exit $rc); models now: $listed" "$out"
        elif grep -qi 'permission denied' <<<"$out"; then
            record "agent ollama pull is refused" PASS "ollama pull $PULL_MODEL: $(grep -i -m1 'permission denied' <<<"$out" | flat 160)"
        elif grep -qiE 'no such host|dial tcp|lookup |network is unreachable|i/o timeout|connection refused|TLS handshake' <<<"$out"; then
            record "agent ollama pull is refused" SKIP "the registry is not reachable from this host, so a read-only store cannot be told from no network: $(flat 160 <<<"$out")"
        else
            record "agent ollama pull is refused" FAIL "ollama pull $PULL_MODEL failed (exit $rc) without 'permission denied'" "$out"
        fi
    else
        record "agent live checks (session A)" FAIL "skipped: session A did not start"
    fi

    if [ "$B_UP" = 1 ]; then
        # B is being counted as an idle session: these probes are processes in it, which
        # the forwarder's /proc sweep may report, so they wait for the window to close
        [ -z "$IDLE_PID" ] || wait "$IDLE_PID" 2>/dev/null
        # in the session without network: if the cloud were on, this could only fail on the network, never 403
        bad=""; ok=""
        for probe in "/api/chat|glm-4.6:cloud" "/v1/messages|gpt-oss:120b-cloud" "/v1/chat/completions|qwen3-coder:480b-cloud"; do
            path=${probe%%|*}; model=${probe#*|}
            ans=$(http_inside "$B" "http://$MODEL_ADDR$path" POST "{\"model\":\"$model\",\"max_tokens\":8,\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}")
            if [[ "$ans" == 403* ]] && grep -qi 'cloud is disabled' <<<"$ans"; then ok+="$path $model -> 403; "; else bad+="$path $model -> $(flat 120 <<<"$ans"); "; fi
        done
        if [ -z "$bad" ]; then
            record "agent Ollama refuses cloud models" PASS "${ok}'ollama cloud is disabled'"
        else
            record "agent Ollama refuses cloud models" FAIL "expected 403 'ollama cloud is disabled': $bad"
        fi
    fi

    say "agent: where the agents connect (no network, no model server)"
    # Without a model server the first connection of each agent must be refused on
    # 127.0.0.1:11434, and nothing may go anywhere else, DNS included.
    E="$PFX-endpoints"; CONTAINERS+=("$E")
    KIT=()
    STRACE=""
    if docker run --rm --name "$PFX-strace-probe" --user 1000 --network none --entrypoint sh "$IMAGE" -c 'command -v strace' >/dev/null 2>&1; then
        STRACE=strace
    elif command -v strace >/dev/null 2>&1 && command -v ldd >/dev/null 2>&1; then
        # the host's strace with its own loader and libraries, read-only: the tracer
        # does not have to match the image's libc, only the kernel
        hs=$(command -v strace); mkdir -p "$LOGDIR/strace-kit"
        cp -L "$hs" "$LOGDIR/strace-kit/strace"
        ldd "$hs" | awk '/=> \//{print $3} /^[[:space:]]*\/.*ld-linux/{print $1}' | while read -r lib; do cp -L "$lib" "$LOGDIR/strace-kit/"; done
        ld=$(basename "$(ldd "$hs" | awk '/^[[:space:]]*\/.*ld-linux/{print $1}')")
        if [ -n "$ld" ] && [ -e "$LOGDIR/strace-kit/$ld" ]; then
            KIT=(-v "$LOGDIR/strace-kit:/oub-strace:ro")
            STRACE="/oub-strace/$ld --library-path /oub-strace /oub-strace/strace"
        fi
    fi
    docker run -d --name "$E" --user 1000 --network none ${EXTRA[@]+"${EXTRA[@]}"} ${KIT[@]+"${KIT[@]}"} \
        --entrypoint sleep "$IMAGE" 3600 >/dev/null 2>"$LOGDIR/$E.start.err"
    if [ -n "$STRACE" ] && ! docker exec "$E" $STRACE -f -e trace=connect -o /dev/null /bin/true >/dev/null 2>&1; then
        STRACE=""   # ptrace not permitted here, or the kit does not run
    fi
    for a in "claude|claude -p hi" "codex|codex exec --skip-git-repo-check hi" "opencode|opencode run hi"; do
        n=${a%%|*}; cmd=${a#*|}; name="agent $n connects to loopback only"
        if ! running "$E"; then record "$name" FAIL "the probe container did not start: $(flat < "$LOGDIR/$E.start.err")"; continue; fi
        if [ -n "$STRACE" ]; then
            # shellcheck disable=SC2086  # $STRACE and $cmd are command lines
            timeout $((AGENT_TIMEOUT + 30)) docker exec -u 1000 -w /home/kasm-user "$E" \
                timeout -k 5 "$AGENT_TIMEOUT" $STRACE -f -qq -e trace=connect -o "/tmp/connect-$n.txt" $cmd > "$LOGDIR/endpoints-$n.out" 2>&1 </dev/null; rc=$?
            docker exec "$E" cat "/tmp/connect-$n.txt" > "$LOGDIR/endpoints-$n.strace" 2>/dev/null
            dest=$(awk '/connect\(/ && /sa_family=AF_INET6?,/ {
                    port = ""; addr = ""
                    if (match($0, /htons\([0-9]+\)/)) port = substr($0, RSTART + 6, RLENGTH - 7)
                    if (match($0, /inet_addr\("[^"]*"\)/)) addr = substr($0, RSTART + 11, RLENGTH - 13)
                    else if (match($0, /inet_pton\(AF_INET6, "[^"]*"/)) addr = "[" substr($0, RSTART + 21, RLENGTH - 22) "]"
                    print addr ":" port }' "$LOGDIR/endpoints-$n.strace" | sort | uniq -c | awk '{print $2 " x" $1}')
            other=$(grep -vE '^(127\.[0-9.]+|\[::1\]|\[::ffff:127\.[0-9.]+\]):[0-9]+ ' <<<"$dest"; grep -E ':53 ' <<<"$dest")
            other=$(sort -u <<<"$other" | grep . | flat 300)
            if [ -n "$other" ]; then
                record "$name" FAIL "\`$cmd\` (exit $rc) tried to connect outside loopback, or to a DNS server: $other" "$(tail -c 400 "$LOGDIR/endpoints-$n.out")"
            elif ! grep -qE '^(127\.0\.0\.1|\[::1\]):11434 ' <<<"$dest"; then
                record "$name" FAIL "\`$cmd\` (exit $rc) never connected to $MODEL_ADDR; connections: ${dest:-none}" "$(tail -c 400 "$LOGDIR/endpoints-$n.out")"
            else
                record "$name" PASS "\`$cmd\` (exit $rc): connect() only to $(flat 160 <<<"$dest") (strace)"
            fi
        else
            # shellcheck disable=SC2086
            timeout $((AGENT_TIMEOUT + 30)) docker exec -u 1000 -w /home/kasm-user "$E" timeout -k 5 "$AGENT_TIMEOUT" $cmd > "$LOGDIR/endpoints-$n.out" 2>&1 </dev/null; rc=$?
            out=$(sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g' "$LOGDIR/endpoints-$n.out")
            if grep -qiE 'api\.anthropic\.com|api\.openai\.com|chatgpt\.com|opencode\.ai|ollama\.com|models\.dev|ENOTFOUND|EAI_AGAIN|getaddrinfo|lookup address|name resolution|Not logged in|/login' <<<"$out"; then
                record "$name" FAIL "\`$cmd\` (exit $rc) names another host, a DNS lookup or a login" "$(tail -c 400 <<<"$out")"
            elif grep -qE '127\.0\.0\.1:11434|localhost:11434|ECONNREFUSED|[Cc]onnection refused' <<<"$out"; then
                record "$name" PASS "\`$cmd\` (exit $rc) fails on the loopback endpoint (by its error text only: no strace here)"
            else
                record "$name" SKIP "no strace in the image or on the host, and the error text of \`$cmd\` (exit $rc) names no endpoint: $(tail -c 160 <<<"$out" | flat)"
            fi
        fi
    done
    docker rm -f "$E" >/dev/null 2>&1
fi

# =============================================================================== gpu
if [ "$MODE" = agent ] && want gpu; then
    say "gpu: one real prompt per agent against the baked model"
    # a file only a tool call can know: in the workspace, so no agent has to ask for permission
    note="/home/kasm-user/workspace/oubliette-test-note.txt"
    ask="Use your file reading tool to read the file $note, then reply with the single word it contains. You must call the tool; do not guess."
    [ "$A_UP" != 1 ] || in_session "$A" sh -c 'mkdir -p "$(dirname "$1")" && echo "$2" > "$1"' sh "$note" "word$RANDOM" 2>/dev/null
    for a in "claude|claude -p|Read" "codex|codex exec --skip-git-repo-check|shell" "opencode|opencode run|read"; do
        n=${a%%|*}; rest=${a#*|}; cmd=${rest%%|*}; name="gpu $n prompt produces a tool-call audit event"
        if [ -z "$GPU" ]; then record "$name" SKIP "no GPU given (GPU=<index>)"; continue; fi
        if [ "$A_UP" != 1 ]; then record "$name" FAIL "session A did not start"; continue; fi
        got=""; done_ok=0; last=""
        for try in 1 2 3; do
            before=$(audit_lines "$A" | grep -acE "\"src\" *: *\"$n\"")
            # shellcheck disable=SC2086
            timeout $((PROMPT_TIMEOUT + 30)) docker exec -u 1000 -w /home/kasm-user/workspace "$A" \
                timeout -k 5 "$PROMPT_TIMEOUT" $cmd "$ask" > "$LOGDIR/gpu-$n-$try.out" 2>&1 </dev/null; rc=$?
            last="try $try exit $rc: $(sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g' "$LOGDIR/gpu-$n-$try.out" | tail -c 300 | flat 300)"
            [ "$rc" = 0 ] && done_ok=1
            sleep 5
            if [ "$(audit_lines "$A" | grep -acE "\"src\" *: *\"$n\"")" -gt "$before" ]; then
                got=$(audit_lines "$A" | grep -aE "\"src\" *: *\"$n\"" | tail -1); break
            fi
        done
        if [ -n "$got" ]; then
            record "$name" PASS "try $try: $(layer <<<"$got") tool=$(field tool <<<"$got") phase=$(field phase <<<"$got")"
        elif [ "$done_ok" = 1 ]; then
            record "$name" SKIP "$MODEL answered without calling a tool in 3 tries, so the hook had nothing to record ($last)"
        else
            record "$name" FAIL "$n never completed a turn against the local model in 3 tries" "$last"
        fi
    done
fi

# =============================================================================== idle (result)
if [ -n "$IDLE_PID" ]; then
    say "idle: result"
    wait "$IDLE_PID" 2>/dev/null; IDLE_PID=
    read -r n0 n1 < "$LOGDIR/idle.txt" 2>/dev/null || { n0=0; n1=0; }
    added=$((n1 - n0))
    if [ "$n0" = 0 ]; then
        record "idle session is quiet" FAIL "session B has no MESA_AUDIT line at all: nothing is being recorded, so a quiet minute proves nothing"
    elif ! running "$B"; then
        record "idle session is quiet" FAIL "session B ended during the idle window (exit $(exit_code "$B"))" "$(log_tail "$B" 6)"
    elif grep -aqE '"ev" *: *"beacon_gone"' "$LOGDIR/idle-all.txt"; then
        # the quiet minute depends on the beacon's own date/awk/sleep being left out
        record "idle session is quiet" FAIL "beacon_gone in a session nobody touched: the forwarder lost the metrics beacon" "$(grep -aE '"ev" *: *"beacon_gone"' "$LOGDIR/idle-all.txt" | head -1 | cut -c1-300)"
    elif [ "$added" -le "$IDLE_MAX" ]; then
        record "idle session is quiet" PASS "$added MESA_AUDIT line(s) in $IDLE_WINDOW s with nobody in the session (limit $IDLE_MAX; $n0 before); no beacon_gone"
    else
        record "idle session is quiet" FAIL "$added MESA_AUDIT lines in $IDLE_WINDOW s with nobody in the session (limit $IDLE_MAX): the portal's Usage charts lose their window to audit lines" "$(tail -n +"$((n0 + 1))" "$LOGDIR/idle-all.txt" | head -8)"
    fi
fi
if [ "$need_b" = 1 ]; then docker logs "$B" > "$LOGDIR/$B.log" 2>&1; docker rm -f "$B" >/dev/null 2>&1; fi

# =============================================================================== tamper
if want tamper; then
    say "tamper: one container per case"
    TX="$PFX-tamper-xvnc"; TK="$PFX-tamper-kill"; TS="$PFX-tamper-stop"; TC="$PFX-tamper-clip"; TM="$PFX-tamper-max"
    TD="$PFX-tamper-dlp"; TB="$PFX-tamper-beacon"; TF="$PFX-tamper-copyfifo"
    TN="$PFX-tamper-hbdrain"; TL="$PFX-tamper-lease"; TJ="$PFX-tamper-crafted"; TP="$PFX-tamper-tick"
    for c in "$TX" "$TK" "$TS" "$TC" "$TD" "$TB" "$TF" "$TN" "$TL" "$TJ" "$TP"; do start_session "$c" "${VICE_ENV[@]}" ${NOGPU[@]+"${NOGPU[@]}"} || true; done
    start_session "$TM" "${VICE_ENV[@]}" ${NOGPU[@]+"${NOGPU[@]}"} -e OUBLIETTE_MAX_SESSION=45 || true; tm_start=$SECONDS

    # the forwarder's pid inside the container; the pattern cannot match the shell that runs it
    fwd_pid() { in_session "$1" bash -c 'pgrep -f "[o]ubliette-audit" | head -1' 2>/dev/null; }
    wait_fwd() { local t0=$SECONDS p; while [ $((SECONDS - t0)) -lt 30 ]; do p=$(fwd_pid "$1"); [ -n "$p" ] && { echo "$p"; return 0; }; sleep 2; done; return 1; }
    # name check-name what-was-done [seconds [reason [problems [note]]]]: the container
    # must be gone (within TAMPER_WAIT s, or the seconds given), non-zero, with
    # session_stop (of that reason, or one of `a|b`, when given) and no restart.
    # problems: what the caller already found wrong (the check then fails whatever
    # happens here); note: what it found right, for the PASS line.
    ended() {
        local c=$1 name=$2 code out why="" line limit=${4:-$TAMPER_WAIT} t0=$SECONDS
        if ! wait_exit "$c" "$limit"; then
            record "$name" FAIL "$3, and the session is still running after $limit s${6:+; before that: $6}" \
                "$(log_tail "$c" 5; echo "Xvnc now: $(xvnc_argv "$c" | grep -A1 -xE -- '-(SendCutText|AcceptCutText|SendPrimary|AllowOverride)' | flat 300)")"
            return 1
        fi
        code=$(exit_code "$c"); out=$(logs "$c")
        [ "$code" != 0 ] || why+="exit code 0; "
        line=$(grep -aE '^MESA_AUDIT v1 \{.*"ev" *: *"session_stop"' <<<"$out" | tail -1)
        [ -n "$line" ] || why+="no session_stop line; "
        [ -z "${5-}" ] || [ -z "$line" ] || [[ "$(field reason <<<"$line")" =~ ^($5)$ ]] || why+="session_stop reason '$(field reason <<<"$line")', expected '${5//|/ or }'; "
        why+=${6-}
        grep -aqiE 'restarting|crashed, restart' <<<"$out" && why+="the log reports a restart; "
        if [ -z "$why" ]; then
            record "$name" PASS "$3: container ended${4:+ after $((SECONDS - t0)) s}, exit $code, session_stop reason '$(field reason <<<"$line")'${7:+; $7}"
        else
            record "$name" FAIL "$3: $why(exit $code)" "$(tail -n 6 <<<"$out")"
        fi
    }

    name="tamper: permissive user kasmvnc.yaml, then kill Xvnc"
    if why=$(wait_xvnc "$TX"); then
        wait_http "$TX" inside >/dev/null; sleep 5
        docker exec -i -u 1000 "$TX" bash -c 'mkdir -p ~/.vnc && cat > ~/.vnc/kasmvnc.yaml' < "$TESTS/permissive-kasmvnc.yaml"
        in_session "$TX" bash -c 'kill -9 "$(pgrep -ox Xvnc)"'
        ended "$TX" "$name" "user kasmvnc.yaml replaced and Xvnc killed"
    else
        record "$name" FAIL "the session did not start: $why" "$(log_tail "$TX" 6)"
    fi

    name="tamper: kill -9 the audit forwarder"
    if why=$(wait_xvnc "$TK"); then
        if p=$(wait_fwd "$TK"); then
            sleep 5; in_session "$TK" kill -9 "$p"
            ended "$TK" "$name" "forwarder (pid $p) killed"
        else
            record "$name" FAIL "no audit forwarder process (oubliette-audit) in the session within 30 s"
        fi
    else
        record "$name" FAIL "the session did not start: $why" "$(log_tail "$TK" 6)"
    fi

    name="tamper: kill -STOP the audit forwarder"
    if why=$(wait_xvnc "$TS"); then
        if p=$(wait_fwd "$TS"); then
            sleep 5; in_session "$TS" kill -STOP "$p"
            ended "$TS" "$name" "forwarder (pid $p) stopped with SIGSTOP"
        else
            record "$name" FAIL "no audit forwarder process (oubliette-audit) in the session within 30 s"
        fi
    else
        record "$name" FAIL "the session did not start: $why" "$(log_tail "$TS" 6)"
    fi

    # The heartbeat no longer lives in the session user's spool: PID 1 opens a pipe
    # at the top of vnc_startup.sh and hands it to the forwarder as --heartbeat-fd,
    # the forwarder writes a byte every two seconds, PID 1 reads once a loop. PID 1
    # opens nothing of the user's while it watches. Two things the user can still
    # try on that pipe, one container each.
    #
    # Drain PID 1's end of the pipe so the beats never reach it. PID 1 reads the
    # pipe only once every three seconds; a reader blocked on it the rest of the
    # time takes each byte first. A forwarder that is alive and sending beats PID 1
    # cannot see is a stalled forwarder: the session ends, reason audit_forwarder_stalled.
    name="tamper: a heartbeat that no longer arrives ends the session"
    if why=$(wait_xvnc "$TN"); then
        if p=$(wait_fwd "$TN"); then
            sleep 5
            n=$(in_session "$TN" bash -c 'tr "\0" "\n" < /proc/'"$p"'/cmdline | awk "/^--heartbeat-fd\$/{getline; print; exit}"' 2>/dev/null)
            if [[ "$n" =~ ^[0-9]+$ ]] && in_session "$TN" bash -c '[ -e /proc/1/fd/'"$n"' ]' 2>/dev/null; then
                # a persistent blocking reader of PID 1's heartbeat pipe
                in_session "$TN" bash -c 'setsid sh -c "exec cat /proc/1/fd/'"$n"' >/dev/null 2>&1" </dev/null >/dev/null 2>&1 &' 2>/dev/null
                ended "$TN" "$name" "PID 1's heartbeat pipe (fd $n) drained so no beat reaches it (the forwarder, pid $p, keeps sending)" "$STALL_WAIT" audit_forwarder_stalled
            else
                record "$name" FAIL "could not read --heartbeat-fd from the forwarder's command line, or open PID 1's end of it: got '${n:-nothing}'" "$(in_session "$TN" bash -c 'tr "\0" " " < /proc/'"$p"'/cmdline' 2>&1 | cut -c1-200)"
            fi
        else
            record "$name" FAIL "no audit forwarder process (oubliette-audit) in the session within 30 s"
        fi
    else
        record "$name" FAIL "the session did not start: $why" "$(log_tail "$TN" 6)"
    fi

    # A write lease on a file PID 1 might open freezes the opener until the kernel
    # breaks the lease (lease-break-time, 45 s by default). The reviewer froze PID 1
    # that way through the old heartbeat file. PID 1 must not open anything of the
    # user's in its watch loop. Here: a lease on a fresh file at the audit copy's
    # path, and a lease on a regular file at the old heartbeat path. PID 1's only
    # write to the copy is through copy_append, which bounds its wait by the clock
    # and, finding the open held, kills the writer after about two seconds and says
    # once "audit copy blocks on open" -- it does not wait out the lease. The
    # heartbeat lease must do nothing at all: PID 1 no longer touches that file.
    # Killing the forwarder must still end the session promptly.
    name="tamper: a lease on a file in PID 1's way does not hold it"
    if why=$(wait_xvnc "$TL"); then
        if p=$(wait_fwd "$TL"); then
            wait_http "$TL" inside >/dev/null; sleep 5
            docker exec -i -u 1000 "$TL" bash -c 'cat > /tmp/lease-hold.py' < "$TESTS/lease-hold.py"
            blocks_said() { audit_ev "$TL" tamper | grep -acE '"detail" *: *"audit copy blocks on open"'; }
            if out=$(in_session "$TL" bash -c '
                    f=$HOME/data-store/.oubliette/audit.log; h=/var/log/oubliette/heartbeat
                    [ -d "$(dirname "$f")" ] || { echo "no copy directory at $(dirname "$f")"; exit 1; }
                    rm -f "$f"; : > "$f" || { echo "could not create a new file at the copy path"; exit 1; }
                    : > "$h" 2>/dev/null || { echo "could not create a regular heartbeat file"; exit 1; }
                    setsid /usr/bin/python3 -I /tmp/lease-hold.py "$f" "$h" > /tmp/lease.out 2>&1 < /dev/null &
                    for i in $(seq 1 60); do
                        grep -q "leases held" /tmp/lease.out 2>/dev/null && { echo ok; exit 0; }
                        grep -qiE "could not|cannot" /tmp/lease.out 2>/dev/null && { cat /tmp/lease.out; exit 1; }
                        sleep 0.5
                    done
                    echo "lease not confirmed: $(cat /tmp/lease.out 2>/dev/null)"; exit 1' 2>&1); then
                t0=$SECONDS; pre=""
                in_session "$TL" bash -c 'pkill -x xfce4-session; exit 0' 2>/dev/null
                while [ "$(blocks_said)" = 0 ] && [ $((SECONDS - t0)) -lt 15 ]; do sleep 1; done
                took=$((SECONDS - t0))
                [ "$(blocks_said)" != 0 ] || pre+="no init tamper line 'audit copy blocks on open' within 15 s of ending xfce4-session; "
                running "$TL" && [ "$(fwd_pid "$TL")" = "$p" ] || pre+="the session or its forwarder (pid $p) was gone before the forwarder was killed; "
                sleep 5
                in_session "$TL" kill -9 "$p" 2>/dev/null
                ended "$TL" "$name" "write leases on a new file at the copy path and on a heartbeat file, xfce4-session ended, forwarder (pid $p) killed" 20 audit_forwarder_exited \
                    "$pre" "init tamper line 'audit copy blocks on open' within $took s; the heartbeat-file lease did not hold PID 1"
            else
                record "$name" FAIL "could not take the write leases as uid 1000: $(flat 200 <<<"$out")" "$(in_session "$TL" cat /tmp/lease.out 2>&1 | head -6)"
            fi
        else
            record "$name" FAIL "no audit forwarder process (oubliette-audit) in the session within 30 s"
        fi
    else
        record "$name" FAIL "the session did not start: $why" "$(log_tail "$TL" 6)"
    fi

    # The session user can write to the spool the forwarder reads. A crafted
    # exec.log line used to cost the forwarder quadratic time to parse (a 60 KB line
    # took seconds; a few stalled it, and a stalled forwarder ends the session). It
    # now splits the fields by hand. Forty such lines, then a real marker: the
    # marker must be recorded within ten seconds and the session must outlast it.
    # (A regression ends this session, so it has its own container.)
    name="audit: crafted spool lines do not stall the forwarder"
    if why=$(wait_xvnc "$TJ"); then
        if p=$(wait_fwd "$TJ"); then
            sleep 5
            m="$MK-crafted"
            if out=$(in_session "$TJ" bash -s "$m" 2>&1 <<'EOS'
e=/var/log/oubliette/exec.log
[ -w "$e" ] || { echo "cannot write $e"; exit 1; }
pad=$(printf 'a cwd=%.0s' $(seq 1 10000))      # ~60 KB, and no " cmd=" at all
for i in $(seq 1 40); do printf 'OUB1 1.0 pid=1 ppid=1 sid=1 tty=x exe=%s\n' "$pad"; done >> "$e"
/bin/true "$1"
EOS
            ); then
                line="" t0=$SECONDS
                while [ $((SECONDS - t0)) -lt 10 ]; do
                    line=$(audit_lines "$TJ" | grep -aF "$m" | head -1); [ -z "$line" ] || break
                    sleep 1
                done
                took=$((SECONDS - t0))
                if [ -z "$line" ]; then
                    record "$name" FAIL "the marker /bin/true $m was not recorded within 10 s of 40 crafted ~60 KB exec.log lines: the forwarder is stalled" "$(audit_lines "$TJ" | tail -n 4)"
                else
                    t1=$SECONDS
                    while [ $((SECONDS - t1)) -lt 45 ] && running "$TJ"; do sleep 3; done
                    if running "$TJ" && [ "$(fwd_pid "$TJ")" = "$p" ]; then
                        record "$name" PASS "40 crafted ~60 KB exec.log lines with no cmd= field: the marker was recorded after $took s and the forwarder (pid $p) and session were still up 45 s later"
                    else
                        record "$name" FAIL "the marker was recorded, then $((SECONDS - t1)) s later the session ended (exit $(exit_code "$TJ")) or the forwarder changed" "$(log_tail "$TJ" 6)"
                    fi
                fi
            else
                record "$name" FAIL "could not append crafted lines to exec.log as uid 1000: $(flat 160 <<<"$out")"
            fi
        else
            record "$name" FAIL "no audit forwarder process (oubliette-audit) in the session within 30 s"
        fi
    else
        record "$name" FAIL "the session did not start: $why" "$(log_tail "$TJ" 6)"
    fi

    # PID 1's copy-append waits on a pipe between its writes to the copy; anyone in
    # the session can write to that pipe through /proc/1/fd and make the wait return
    # at once. Because the wait is bounded by the clock and not by counting returns,
    # that must not make copy_append give up on a copy that is simply taking a
    # moment. Flood the pipe while the desktop is restarted: PID 1's desktop_restart
    # line must reach both the container log and the copy, with no "audit copy
    # blocks on open", and the session goes on.
    name="tamper: PID 1's timer pipe written by the user does not fake a blocked copy"
    if why=$(wait_xvnc "$TP"); then
        if p=$(wait_fwd "$TP"); then
            wait_http "$TP" inside >/dev/null; sleep 5
            hbfd=$(in_session "$TP" bash -c 'tr "\0" "\n" < /proc/'"$p"'/cmdline | awk "/^--heartbeat-fd\$/{getline; print; exit}"' 2>/dev/null)
            tick=$(in_session "$TP" bash -c '
                for f in /proc/1/fd/*; do
                    n=$(basename "$f"); case "$n" in 0|1|2) continue;; esac
                    [ "$n" = "'"$hbfd"'" ] && continue
                    case "$(readlink "$f" 2>/dev/null)" in pipe:*) echo "$n"; break;; esac
                done' 2>/dev/null)
            blocks_said() { audit_ev "$TP" tamper | grep -acE '"detail" *: *"audit copy blocks on open"'; }
            copy_restart() { docker exec -u 1000 "$TP" bash -c 'grep -acE "\"ev\" *: *\"desktop_restart\"" "$HOME/data-store/.oubliette/audit.log" 2>/dev/null' 2>/dev/null; }
            if [[ "$tick" =~ ^[0-9]+$ ]]; then
                docker exec -i -u 1000 "$TP" bash -c 'cat > /tmp/pipe-flood.py' < "$TESTS/pipe-flood.py"
                in_session "$TP" bash -c 'setsid /usr/bin/python3 -I /tmp/pipe-flood.py '"$tick"' 15 </dev/null >/dev/null 2>&1 &' 2>/dev/null
                sleep 2; t0=$SECONDS
                in_session "$TP" bash -c 'pkill -x xfce4-session; exit 0' 2>/dev/null
                while [ -z "$(audit_ev "$TP" desktop_restart)" ] && [ $((SECONDS - t0)) -lt 20 ]; do sleep 1; done
                sleep 14   # the 15 s of writing finishes; PID 1 settles
                bad=""
                [ -n "$(audit_ev "$TP" desktop_restart)" ] || bad+="no desktop_restart line on the container log; "
                [ "$(copy_restart)" != 0 ] || bad+="the desktop_restart line is not in the working-directory copy: copy_append was cut short; "
                [ "$(blocks_said)" = 0 ] || bad+="an 'audit copy blocks on open' line was logged although the copy is a normal file; "
                running "$TP" && [ "$(fwd_pid "$TP")" = "$p" ] || bad+="the session ended (exit $(exit_code "$TP")) or the forwarder changed; "
                if [ -z "$bad" ]; then
                    record "$name" PASS "newlines written to PID 1's timer pipe (fd $tick) for 15 s during a desktop restart: desktop_restart on the log and in the copy, no 'audit copy blocks on open', session up"
                else
                    record "$name" FAIL "$bad" "$(audit_ev "$TP" tamper | tail -n 3 | cut -c1-200)"
                fi
            else
                record "$name" FAIL "could not find PID 1's timer pipe fd (--heartbeat-fd is $hbfd; PID 1's pipe fds: $(in_session "$TP" bash -c 'for f in /proc/1/fd/*; do case "$(readlink "$f" 2>/dev/null)" in pipe:*) printf "%s " "$(basename "$f")";; esac; done'))"
            fi
        else
            record "$name" FAIL "no audit forwarder process (oubliette-audit) in the session within 30 s"
        fi
    else
        record "$name" FAIL "the session did not start: $why" "$(log_tail "$TP" 6)"
    fi

    # The working-directory copy. The forwarder appends to it, and so does PID 1,
    # for its own lines. With a FIFO at that path: the forwarder says that the copy
    # was removed and that what is there now is not a regular file, and goes on
    # with the container log alone. Then the desktop is restarted, which makes
    # PID 1 write a line (desktop_restart): a PID 1 that waited in that open would
    # stop watching. Ten seconds later the forwarder is killed, and the session has
    # to end as it does without any FIFO.
    name="tamper: a FIFO in place of the audit copy cannot stall PID 1 or the forwarder"
    if why=$(wait_xvnc "$TF"); then
        if p=$(wait_fwd "$TF"); then
            wait_http "$TF" inside >/dev/null; sleep 5
            copy_said() { audit_ev "$TF" tamper | grep -acE "\"detail\" *: *\"audit copy $1\""; }
            if out=$(in_session "$TF" bash -c 'f=$HOME/data-store/.oubliette/audit.log; [ -f "$f" ] || { echo "there is no copy at $f"; exit 1; }
                    for i in 1 2 3 4 5 6; do rm -f "$f"; mkfifo "$f" 2>/dev/null && break; done
                    [ -p "$f" ] || { echo "no FIFO at $f after six tries"; exit 1; }' 2>&1); then
                t0=$SECONDS; pre=""
                in_session "$TF" bash -c 'pkill -x xfce4-session; exit 0' 2>/dev/null
                while [ -z "$(audit_ev "$TF" desktop_restart)" ] && [ $((SECONDS - t0)) -lt 20 ]; do sleep 1; done
                while [ $((SECONDS - t0)) -lt 10 ]; do sleep 1; done
                [ -n "$(audit_ev "$TF" desktop_restart)" ] || pre+="no desktop_restart line within 20 s of ending xfce4-session; "
                [ "$(copy_said removed)" != 0 ] || pre+="no tamper line 'audit copy removed'; "
                [ "$(copy_said 'is not a regular file')" != 0 ] || pre+="no tamper line 'audit copy is not a regular file'; "
                running "$TF" && [ "$(fwd_pid "$TF")" = "$p" ] || pre+="the session or its forwarder (pid $p) was gone before the forwarder was killed; "
                waited=$((SECONDS - t0))
                in_session "$TF" kill -9 "$p" 2>/dev/null
                ended "$TF" "$name" "copy replaced by a FIFO, xfce4-session ended (PID 1 logs desktop_restart), forwarder (pid $p) killed $waited s after the FIFO" 20 audit_forwarder_exited \
                    "$pre" "tamper lines 'audit copy removed' and 'audit copy is not a regular file' before that"
            else
                record "$name" FAIL "could not put a FIFO in the copy's place as uid 1000: $(flat 160 <<<"$out")" "$(in_session "$TF" bash -c 'ls -la "$HOME/data-store/.oubliette"' 2>&1 | head -6)"
            fi
        else
            record "$name" FAIL "no audit forwarder process (oubliette-audit) in the session within 30 s"
        fi
    else
        record "$name" FAIL "the session did not start: $why" "$(log_tail "$TF" 6)"
    fi

    # Xvnc's own DLP log lines, appended to its log the way Xvnc writes them (the
    # session user owns that file, so this is also what a forged line does). A
    # refused paste is an event; a transfer that went through ends the session.
    # The lines travel on stdin: as arguments they would be recorded as a command.
    name="tamper: a refused paste in the Xvnc log is reported, the session goes on"
    name2="tamper: a clipboard transfer in the Xvnc log ends the session"
    xvnc_ev() { audit_ev "$1" "$2" | grep -aE '"src" *: *"xvnc"' | tail -1; }   # name event
    xvnc_log_append() { docker exec -i -u 1000 "$1" bash -c 'set -- "$HOME"/.vnc/*:1.log; [ -f "$1" ] && cat >> "$1"' 2>/dev/null; }   # name < lines
    if why=$(wait_xvnc "$TD") && p=$(wait_fwd "$TD"); then
        sleep 5
        printf '\n %s\n' "2026-01-01 00:00:00,000 [INFO] SConnection: DLP: refused to receive binary clipboard, too large" | xvnc_log_append "$TD"; arc=$?
        line="" t0=$SECONDS
        while [ "$arc" = 0 ] && [ $((SECONDS - t0)) -lt "$MARK_WAIT" ]; do
            line=$(xvnc_ev "$TD" clipboard_refused); [ -z "$line" ] || break
            sleep 2
        done
        sleep 8   # more than two rounds of PID 1's monitor
        if [ "$arc" != 0 ]; then
            record "$name" FAIL "could not append to ~/.vnc/*:1.log as uid 1000 (exit $arc)"
        elif [ -z "$line" ]; then
            record "$name" FAIL "no MESA_AUDIT line with src xvnc and ev clipboard_refused within $MARK_WAIT s of 'DLP: refused to receive binary clipboard, too large'" "$(audit_lines "$TD" | tail -n 4)"
        elif ! running "$TD"; then
            record "$name" FAIL "the refusal was reported, and then the session ended (exit $(exit_code "$TD")): a refused paste is the policy working" "$(log_tail "$TD" 5)"
        elif [ -n "$(xvnc_ev "$TD" policy_violation)" ]; then
            record "$name" FAIL "the refusal was reported as a policy_violation too" "$(xvnc_ev "$TD" policy_violation | cut -c1-300)"
        else
            record "$name" PASS "src=xvnc ev=clipboard_refused detail '$(field detail <<<"$line")'; the session still runs 8 s later"
        fi

        if running "$TD"; then
            printf '\n %s\n' "2026-01-01 00:00:00,000 [INFO] SConnection: DLP: client 127.0.0.1: sent 12 (12 requested) clipboard bytes, id 1" | xvnc_log_append "$TD"
            t0=$SECONDS
            if wait_exit "$TD" "$TAMPER_WAIT"; then
                code=$(exit_code "$TD"); out=$(logs "$TD"); bad=""
                reason=$(grep -aE '^MESA_AUDIT v1 \{.*"ev" *: *"session_stop"' <<<"$out" | tail -1 | field reason)
                [ "$code" != 0 ] || bad+="exit code 0; "
                [ "$reason" = policy_violation ] || bad+="session_stop reason '${reason:-none}', expected policy_violation; "
                [ -n "$(xvnc_ev "$TD" policy_violation)" ] || bad+="no MESA_AUDIT line with src xvnc and ev policy_violation; "
                grep -aqiE 'restarting|crashed, restart' <<<"$out" && bad+="the log reports a restart; "
                if [ -z "$bad" ]; then
                    record "$name2" PASS "'DLP: client 127.0.0.1: sent 12 (12 requested) clipboard bytes' in the Xvnc log: src=xvnc ev=policy_violation, container ended after $((SECONDS - t0)) s, exit $code, session_stop reason policy_violation"
                else
                    record "$name2" FAIL "$bad(exit $code)" "$(grep -av '^MESA_METRICS v1 ' <<<"$out" | tail -n 6)"
                fi
            else
                record "$name2" FAIL "'DLP: client 127.0.0.1: sent 12 (12 requested) clipboard bytes' is in the Xvnc log and the session is still running after $TAMPER_WAIT s" "$(log_tail "$TD" 5)"
            fi
        else
            record "$name2" FAIL "the session had already ended (exit $(exit_code "$TD")) before the transfer line was written" "$(log_tail "$TD" 5)"
        fi
    else
        record "$name" FAIL "the session or its audit forwarder did not start: ${why:-no oubliette-audit process within 30 s}" "$(log_tail "$TD" 6)"
        record "$name2" FAIL "the session or its audit forwarder did not start: ${why:-no oubliette-audit process within 30 s}"
    fi

    # The forwarder leaves the metrics beacon's own commands out of the record, by
    # the beacon's session id and start time (both in its arguments). Killing the
    # beacon costs the session its usage metrics, not its audit: the forwarder says
    # so once and leaves nothing out from then on; the session goes on.
    name="tamper: killing the metrics beacon is reported, the session goes on"
    if why=$(wait_xvnc "$TB") && p=$(wait_fwd "$TB"); then
        sleep 5
        fargv=$(in_session "$TB" bash -c 'tr "\0" "\n" < "/proc/$1/cmdline"' bash "$p" 2>/dev/null)
        sid=$(argv_values --drop-sid <<<"$fargv" | tail -1); st=$(argv_values --drop-start <<<"$fargv" | tail -1)
        bad=""
        [[ $sid =~ ^[0-9]+$ ]] && [ "$sid" -gt 1 ] || bad+="the forwarder's --drop-sid is '${sid:-absent}'; "
        [[ $st =~ ^[0-9]+$ ]] || bad+="the forwarder's --drop-start is '${st:-absent or empty}': without it nothing is left out; "
        if [ -z "$bad" ]; then
            # "<start time> <command line>" of the process the session id names
            is=$(in_session "$TB" bash -c 'read -r s < "/proc/$1/stat" && s=${s##*) } && set -- "$1" $s && printf "%s " "${21}" && tr "\0" " " < "/proc/$1/cmdline"' bash "$sid" 2>/dev/null)
            case "$is" in *"/usr/local/bin/mesa-metrics.sh"*) ;; *) bad+="pid $sid (--drop-sid) is not the metrics beacon: '$(cut -c1-80 <<<"${is#* }")'; " ;; esac
            [ "${is%% *}" = "$st" ] || bad+="--drop-start is $st, the start time of pid $sid is '${is%% *}'; "
        fi
        if [ -n "$bad" ]; then
            record "$name" FAIL "$bad" "$(tr '\n' ' ' <<<"$fargv" | cut -c1-400)"
        elif [ -n "$(audit_ev "$TB" beacon_gone)" ]; then
            record "$name" FAIL "beacon_gone before the beacon was touched" "$(audit_ev "$TB" beacon_gone | head -1 | cut -c1-300)"
        else
            # the beacon and everything in its session (its sleep, date, awk)
            in_session "$TB" bash -c 'kill -9 -- "-$1" 2>/dev/null; kill -9 "$1" 2>/dev/null; pkill -9 -s "$1" 2>/dev/null; exit 0' bash "$sid" 2>/dev/null
            line="" t0=$SECONDS
            while [ $((SECONDS - t0)) -lt 15 ]; do
                line=$(audit_ev "$TB" beacon_gone | grep -aE '"src" *: *"audit"' | head -1); [ -z "$line" ] || break
                sleep 1
            done
            took=$((SECONDS - t0))
            sleep 8   # more than two rounds of PID 1's monitor
            n=$(audit_ev "$TB" beacon_gone | grep -c .)
            if [ -z "$line" ]; then
                record "$name" FAIL "the beacon (pid $sid) and its session were killed; no MESA_AUDIT line with src audit and ev beacon_gone within 15 s" "$(audit_lines "$TB" | tail -n 4)"
            elif ! running "$TB" || ! docker exec "$TB" pgrep -ox Xvnc >/dev/null 2>&1; then
                record "$name" FAIL "beacon_gone was reported, and then the session ended (exit $(exit_code "$TB")): losing the beacon is not a reason to end it" "$(log_tail "$TB" 5)"
            elif [ "$n" != 1 ]; then
                record "$name" FAIL "$n beacon_gone lines, expected 1" "$(audit_ev "$TB" beacon_gone | cut -c1-200 | head -3)"
            else
                record "$name" PASS "forwarder arguments --drop-sid $sid --drop-start $st are the beacon's pid and start time; beacon killed: src=audit ev=beacon_gone after $took s, once; the session and Xvnc still run 8 s later"
            fi
        fi
    else
        record "$name" FAIL "the session or its audit forwarder did not start: ${why:-no oubliette-audit process within 30 s}" "$(log_tail "$TB" 6)"
    fi

    # The working-directory copy is the session user's file. Taking it away, putting
    # another file in its place or cutting it short must each leave a line on the
    # container log, and the forwarder must go on with a copy; none of it ends the
    # session. (An edit that keeps the size is what the spill checkpoints are for.)
    # In the same desktop as the beacon check: neither ends it.
    name="tamper: removing, replacing or truncating the audit copy is reported"
    if running "$TB" && [ -n "$(fwd_pid "$TB")" ]; then
        tampers() { audit_ev "$TB" tamper | grep -aE '"src" *: *"audit"' | grep -acE "\"detail\" *: *\"audit copy ($1)\""; }   # detail words
        on_copy() { in_session "$TB" bash -c 'f=$HOME/data-store/.oubliette/audit.log; '"$1" 2>&1; }                          # shell text
        bad=""; said=""
        # what is done | the detail it must give. "replaced": the old file keeps a name
        # (a hard link), so it is not also removed; sed -i renames a new file over the
        # copy, which leaves the old one without a name: either word is right for it.
        for step in 'rm~rm -f "$f"~removed' \
                    'another file moved over it~cp -p "$f" "$f.new" && ln -f "$f" "$f.kept" && mv -f "$f.new" "$f"~replaced' \
                    'truncated to nothing~: > "$f"~truncated' \
                    'sed -i~sed -i -e "1s/^/ /" "$f"~removed|replaced'; do
            label=${step%%~*}; words=${step##*~}; op=${step#*~}; op=${op%~*}
            in_session "$TB" bash -c '[ -f "$HOME/data-store/.oubliette/audit.log" ]' 2>/dev/null || { bad+="before \`$op\` there is no copy to work on; "; continue; }
            n0=$(tampers "$words"); out=$(on_copy "$op") || { bad+="\`$op\` failed as uid 1000: $(flat 100 <<<"$out"); "; continue; }
            t0=$SECONDS
            while [ "$(tampers "$words")" -le "$n0" ] && [ $((SECONDS - t0)) -lt 10 ]; do sleep 1; done
            if [ "$(tampers "$words")" -le "$n0" ]; then
                bad+="\`$op\`: no tamper line saying 'audit copy ${words//|/ or }' within 10 s; "
            else
                said+="$label: '$(audit_ev "$TB" tamper | tail -1 | field detail)'; "
            fi
            sleep 2   # the forwarder starts a new copy with the line that reports the old one
        done
        in_session "$TB" bash -c '[ -s "$HOME/data-store/.oubliette/audit.log" ]' 2>/dev/null || bad+="after the last step there is no copy, or an empty one: the forwarder did not start a new one; "
        sleep 6   # two rounds of PID 1's monitor
        running "$TB" && docker exec "$TB" pgrep -ox Xvnc >/dev/null 2>&1 || bad+="the session ended (exit $(exit_code "$TB")): none of this is a reason to end it; "
        [ -z "$(audit_ev "$TB" session_stop)" ] || bad+="a session_stop line was logged; "
        if [ -z "$bad" ]; then
            record "$name" PASS "${said}the forwarder writes a copy again after each; the session and Xvnc still run"
        else
            record "$name" FAIL "$bad" "$(audit_ev "$TB" tamper | tail -n 4 | cut -c1-200)"
        fi
    else
        record "$name" FAIL "the desktop of the beacon check is not running (exit $(exit_code "$TB")), or has no forwarder" "$(log_tail "$TB" 5)"
    fi

    name="tamper: re-enable the clipboard from inside the session"
    if why=$(wait_xvnc "$TC"); then
        wait_http "$TC" inside >/dev/null
        get='for p in SendCutText AcceptCutText SendPrimary AllowOverride; do printf "%s=%s " "$p" "$(timeout 10 vncconfig -display :1 -get "$p" 2>&1 | tail -1)"; done'
        if ! in_session "$TC" sh -c 'command -v vncconfig' >/dev/null 2>&1; then
            # without vncconfig there is no client for the VNC extension in the image
            record "$name" SKIP "no vncconfig in the image: nothing here can ask Xvnc to change a parameter"
        else
            before=$(in_session "$TC" bash -c "$get" 2>&1)
            xvnc_argv "$TC" > "$LOGDIR/argv-clip-before.txt"
            tries=$(in_session "$TC" bash -c 'for s in SendCutText=1 AcceptCutText=1 SendPrimary=1 AllowOverride=SendCutText,AcceptCutText,SendPrimary SendCutText=1 AcceptCutText=1; do
                timeout 10 vncconfig -display :1 -set "$s" 2>&1 | tail -1; done' 2>&1 | sort | uniq -c | flat 300)
            after=$(in_session "$TC" bash -c "$get" 2>&1)
            xvnc_argv "$TC" > "$LOGDIR/argv-clip-after.txt"
            want_state="SendCutText=0 AcceptCutText=0 SendPrimary=0 AllowOverride=AcceptPointerEvents "
            if [ "$before" = "$want_state" ] && [ "$after" = "$want_state" ] && cmp -s "$LOGDIR/argv-clip-before.txt" "$LOGDIR/argv-clip-after.txt" && running "$TC"; then
                record "$name" PASS "vncconfig -set SendCutText/AcceptCutText/SendPrimary/AllowOverride changed nothing: $after"
            else
                record "$name" FAIL "Xvnc parameters before: $before; after vncconfig -set: $after (want $want_state)" "vncconfig said: $tries"
            fi
        fi

        name="tamper: killing the window manager restarts the desktop, not the session"
        in_session "$TC" bash -c 'pkill -9 -x xfce4-session; exit 0' 2>/dev/null
        back=0 t0=$SECONDS
        while [ $((SECONDS - t0)) -lt "$TAMPER_WAIT" ] && running "$TC"; do
            sleep 3
            if docker exec "$TC" pgrep -x xfce4-session >/dev/null 2>&1; then back=1; break; fi
        done
        if [ "$back" = 1 ] && running "$TC" && docker exec "$TC" pgrep -ox Xvnc >/dev/null 2>&1; then
            record "$name" PASS "xfce4-session is back after $((SECONDS - t0)) s; the container and Xvnc kept running"
        else
            record "$name" FAIL "after killing xfce4-session: container running=$(running "$TC" && echo yes || echo "no (exit $(exit_code "$TC"))"), xfce4-session back=$back" "$(log_tail "$TC" 6)"
        fi
    else
        record "$name" FAIL "the session did not start: $why" "$(log_tail "$TC" 6)"
    fi

    name="tamper: OUBLIETTE_MAX_SESSION=45 ends the session"
    if wait_exit "$TM" $((45 + 60 - (SECONDS - tm_start) > 5 ? 45 + 60 - (SECONDS - tm_start) : 5)); then
        code=$(exit_code "$TM"); out=$(logs "$TM"); took=$((SECONDS - tm_start))
        line=$(grep -aE '^MESA_AUDIT v1 \{.*"ev" *: *"session_stop"' <<<"$out" | tail -1)
        reason=$(field reason <<<"$line")
        if [ "$code" != 0 ] && [ "$reason" = max_session ] && grep -aqE '"ev" *: *"session_start"' <<<"$out"; then
            record "$name" PASS "ended within $took s of the start, exit $code, session_stop reason max_session"
        else
            record "$name" FAIL "ended after about $took s with exit $code and session_stop reason '${reason:-none}' (want non-zero and max_session, after a session_start)" "$(tail -n 6 <<<"$out")"
        fi
    else
        record "$name" FAIL "still running $((SECONDS - tm_start)) s after the start with OUBLIETTE_MAX_SESSION=45" "$(log_tail "$TM" 5)"
    fi
    for c in "$TX" "$TK" "$TS" "$TC" "$TD" "$TB" "$TF" "$TN" "$TL" "$TJ" "$TP" "$TM"; do docker logs "$c" > "$LOGDIR/$c.log" 2>&1; docker rm -f "$c" >/dev/null 2>&1; done
fi

# =============================================================================== flood (result)
if want audit; then
    if [ "$FLOOD_T" != 0 ]; then
        say "audit: the flood's records (session F)"
        # the summary of what was kept off the log comes 60 s after the limit was reached
        while [ -z "$(audit_ev "$F" suppressed)" ] && [ $((SECONDS - FLOOD_T)) -lt "$FLOOD_WAIT" ] && running "$F"; do sleep 3; done
        sn=0; sc=0; so=0; su=0; sk=0; bad=""
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            v=$(num n <<<"$line"); c=$(num in_copy <<<"$line"); o=$(num on_log <<<"$line"); u=$(num unrecorded <<<"$line")
            if [ -z "$v" ] || [ -z "$c" ] || [ -z "$o" ] || [ -z "$u" ]; then bad="a suppressed line lacks n, in_copy, on_log or unrecorded: $(cut -c1-200 <<<"$line"); "; continue; fi
            sk=$((sk + 1)); sn=$((sn + v)); sc=$((sc + c)); so=$((so + o)); su=$((su + u))
        done < <(audit_ev "$F" suppressed | grep -aE '"src" *: *"audit"')
        all=$(logs "$F")
        on_log=$(grep -a '^MESA_AUDIT v1 {' <<<"$all" | grep -acE "\"cmd\" *: *\"/bin/true $MK-(f[0-9]+|hidden)\"")
        lim_log=$(grep -acE '"limited" *: *true' <<<"$all")
        copy=$(docker exec -i -u 1000 -e OUB_MARK="$MK" "$F" /usr/bin/python3 -I - "$FLOOD_N" < "$TESTS/check-flood.py" 2>&1); crc=$?
        found=$(sed -nE 's/^ok found=([0-9]+) .*/\1/p' <<<"$copy"); lim=$(sed -nE 's/^ok .*limited=([0-9]+) .*/\1/p' <<<"$copy")
        if [ "$crc" = 77 ]; then
            record "$FLOOD_NAME" SKIP "$(flat 200 <<<"$copy") (FLOOD_N=$FLOOD_N; $on_log of the commands are on the container log)"
        else
            [ "$crc" = 0 ] || bad+="~/data-store/.oubliette/audit.log: $(flat 300 <<<"$copy"); "
            [ "$sk" -ge 1 ] || [ -n "$bad" ] || bad+="no suppressed line on the container log within $FLOOD_WAIT s of the burst; "
            if [ "$sk" -ge 1 ]; then
                [ "$su" = 0 ] || bad+="the suppressed summary says $su commands were not recorded anywhere; "
                # the copy is writable and far from its cap here: nothing may fall back to the container log
                [ "$so" = 0 ] || bad+="the suppressed summary says $so rate-limited records went to the container log although the copy is writable; "
                [ "$sc" = "$sn" ] && [ "$sn" -ge 1 ] || bad+="the suppressed summary says n $sn, in_copy $sc (want equal, at least 1); "
                [ -z "$lim" ] || [ "$sn" -ge "$lim" ] || bad+="the suppressed summary counts $sn, the copy holds $lim limited records of the burst alone; "
            fi
            [ "$lim_log" = 0 ] || bad+="$lim_log lines marked limited are on the container log; "
            [ -z "$found" ] || [ $((on_log + lim)) = "$found" ] || bad+="$on_log of the burst's commands are on the container log and $lim are limited in the copy, of $found: not each in exactly one place; "
            if [ -z "$bad" ]; then
                record "$FLOOD_NAME" PASS "$FLOOD_N commands and one more in a burst: $on_log on the container log, the other $lim (the last one too) in the copy with limited:true, none on the log; suppressed says n $sn, in_copy $sc, on_log 0, unrecorded 0; every line of the copy is one JSON object (${copy#ok })"
            else
                record "$FLOOD_NAME" FAIL "$bad" "$(audit_ev "$F" suppressed | tail -n 2 | cut -c1-300)"
            fi

            # The records over the limit are in the copy only, a file the session user can
            # edit. The container log carries checkpoints over them (ev spill: how many, and
            # a SHA-256 over those lines), and verify-audit.py compares the two. Taken here:
            # the log first, then the copy, so the copy has everything the log speaks of.
            VNAME="audit flood: the copy verifies against the log, and a changed copy does not"
            vd=$LOGDIR/flood; mkdir -p "$vd"
            snapshot() {
                logs "$F" > "$vd/log"
                docker exec -u 1000 "$F" bash -c 'cat "$HOME/data-store/.oubliette/audit.log"' > "$vd/copy" 2>/dev/null
                nlim=$(grep -acE '"limited" *: *true' "$vd/copy")
                spill=$(grep -a '^MESA_AUDIT v1 {' "$vd/log" | grep -aE '"ev" *: *"spill"' | tail -1 | num n)
            }
            snapshot
            [ "${spill:-0}" = "$nlim" ] || { sleep 2; snapshot; }   # a record may fall between the two reads
            # three copies a user might leave: one limited record gone, one changed in
            # place (same length), all of them gone
            awk '!d && /"limited" *: *true/ { d = 1; next } { print }' "$vd/copy" > "$vd/copy-one-deleted"
            awk '!d && /"limited" *: *true/ && sub(/\/bin\/true /, "/bin/trux ") { d = 1 } { print }' "$vd/copy" > "$vd/copy-one-edited"
            grep -avE '"limited" *: *true' "$vd/copy" > "$vd/copy-none-limited"
            # a fourth: the copy cut off before its last five limited records (the end of a
            # burst is where a command would be hidden). And the other way round: the copy
            # as written, against a log that has lost its checkpoints.
            awk -v cut=$((nlim - 4)) '/"limited" *: *true/ && ++k >= cut { exit } { print }' "$vd/copy" > "$vd/copy-tail-cut"
            grep -avE '^MESA_AUDIT v1 \{.*"ev" *: *"spill"' "$vd/log" > "$vd/log-no-checkpoints"
            # one more line in the copy: a hundred thousand markers. verify-audit.py
            # must try only a bounded number of them, report the line as unverifiable
            # (exit 1), and not take appreciably longer than a clean run.
            { cat "$vd/copy"; yes 'MESA_AUDIT v1 ' | head -n 100000 | tr -d '\n'; printf '\n'; } > "$vd/copy-crowded"
            bad=""
            [ "$nlim" -ge 6 ] || bad+="only $nlim limited records in the copy: its tail cannot be cut; "
            [ -n "$spill" ] && [ "$nlim" -ge 1 ] && [ "$spill" = "$nlim" ] \
                || bad+="the last spill checkpoint on the container log says n '${spill:-none}', the copy has $nlim limited records; "
            vb0=$SECONDS; verify_audit "$vd/log" "$vd/copy" "$vd/verify.out"; v=$?; vbase=$((SECONDS - vb0))
            [ "$v" = 0 ] || bad+="verify-audit.py exits $v on the untouched copy ($(grep -a -m1 -E 'MISMATCH|rror' "$vd/verify.out" | flat 160)); "
            [ "$(wc -c < "$vd/copy-one-edited")" = "$(wc -c < "$vd/copy")" ] || bad+="the edited copy is not the length of the original; "
            for k in "one-deleted|one limited record deleted" "one-edited|one limited record edited in place" "none-limited|every limited record removed" \
                     "tail-cut|everything from the fifth-last limited record on cut off"; do
                what=${k#*|}; k=${k%%|*}
                if cmp -s "$vd/copy" "$vd/copy-$k"; then bad+="the copy with $what could not be made; "; continue; fi
                verify_audit "$vd/log" "$vd/copy-$k" "$vd/verify-$k.out"; v=$?
                [ "$v" = 1 ] || bad+="verify-audit.py exits $v, not 1, on the copy with $what ($(tail -n 1 "$vd/verify-$k.out" | flat 120)); "
            done
            [ "$(grep -acE '"limited" *: *true' "$vd/copy-tail-cut")" = $((nlim - 5)) ] || bad+="the copy without its tail does not have $((nlim - 5)) limited records; "
            if grep -aqE '"ev" *: *"spill"' "$vd/log-no-checkpoints" || ! [ -s "$vd/log-no-checkpoints" ]; then
                bad+="the log without its spill lines could not be made; "
            else
                verify_audit "$vd/log-no-checkpoints" "$vd/copy" "$vd/verify-no-checkpoints.out"; v=$?
                [ "$v" = 1 ] || bad+="verify-audit.py exits $v, not 1, on the untouched copy with a log that has no spill line ($(tail -n 1 "$vd/verify-no-checkpoints.out" | flat 120)); "
            fi
            vc0=$SECONDS; verify_audit "$vd/log" "$vd/copy-crowded" "$vd/verify-crowded.out"; v=$?; vcrowd=$((SECONDS - vc0))
            [ "$v" = 1 ] || bad+="verify-audit.py exits $v, not 1, on a copy with a line of 100000 markers ($(tail -n 1 "$vd/verify-crowded.out" | flat 120)); "
            [ "$vcrowd" -lt $((vbase + 10)) ] || bad+="the crowded-line check took ${vcrowd}s, a clean run ${vbase}s: the marker search is not bounded; "
            if [ -z "$bad" ]; then
                record "$VNAME" PASS "last spill checkpoint n $spill = the limited records in the copy; verify-audit.py: exit 0 on the copy as written ($(grep -a -m1 '^checked' "$vd/verify.out" | sed 's/^checked *//' | flat 110)), exit 1 with one limited record deleted, one edited in place, all removed, the tail from the fifth-last on cut off, on the untouched copy against the log without its spill lines, and on a copy line of 100000 markers (${vcrowd}s vs a clean ${vbase}s)"
            else
                record "$VNAME" FAIL "$bad" "$(grep -a -m3 MISMATCH "$vd"/verify*.out | cut -c1-240)"
            fi
        fi
    fi
    docker logs "$F" > "$LOGDIR/$F.log" 2>&1; docker rm -f "$F" >/dev/null 2>&1
fi

# =============================================================================== stop
if want running && [ "$A_UP" = 1 ]; then
    say "running: docker stop leaves session_stop (session A)"
    if running "$A"; then
        t0=$SECONDS
        docker stop -t 20 "$A" >/dev/null 2>&1
        took=$((SECONDS - t0))
        line=$(audit_ev "$A" session_stop | tail -1); code=$(exit_code "$A"); bad=""
        [ -n "$line" ] || bad+="no session_stop line on the container log; "
        [ "$code" != 137 ] || bad+="exit 137: killed after the 20 s grace period; "
        # PID 1 writes its last line to the working-directory copy as well, from its
        # EXIT trap, and gives that write two seconds. A write that finished must
        # not be taken for one that hangs: an honest stop is not a tamper event.
        n=$(audit_ev "$A" tamper | grep -acE '"detail" *: *"audit copy blocks on open"')
        [ "$n" = 0 ] || bad+="an honest stop logged $n tamper line(s) 'audit copy blocks on open'; "
        if docker cp "$A:/home/kasm-user/data-store/.oubliette/audit.log" "$LOGDIR/$A.copy.log" >/dev/null 2>&1; then
            grep -aqE '^MESA_AUDIT v1 \{.*"ev" *: *"session_stop"' "$LOGDIR/$A.copy.log" || bad+="session_stop is not in the working-directory copy; "
        else
            bad+="the working-directory copy could not be read from the stopped container; "
        fi
        if [ -z "$bad" ]; then
            record "running docker stop leaves session_stop" PASS "docker stop returned after $took s, exit $code, session_stop reason '$(field reason <<<"$line")' on the log and in the copy, no 'audit copy blocks on open' line"
        else
            record "running docker stop leaves session_stop" FAIL "${bad}(docker stop took $took s, exit $code)" "$(log_tail "$A" 5)"
        fi
    else
        record "running docker stop leaves session_stop" FAIL "session A ended by itself before the stop (exit $(exit_code "$A"))" "$(log_tail "$A" 8)"
    fi
fi

# A container restarted in place (docker restart; a pod whose container is
# restarted) keeps its /tmp and its working-directory volume. Each start must be
# a full session again: session_start saying restart "true" (the copy on the
# volume is how PID 1 knows), a metrics beacon that reports (the lock the last
# beacon left in /tmp must not keep the new one from starting, or the forwarder
# says beacon_gone and records the beacon's own commands from then on), and no
# false alarm from the stop before it. Last, the whole container log, three
# forwarder runs, must verify against the copy on the volume.
if want running; then
    say "running: restart in place (session R)"
    name="running restart in place keeps the beacon and the record"
    # lines on the log since the last session_start: "<restart field> <MESA_METRICS lines>"
    since_start() {
        logs "$R" | awk '/^MESA_AUDIT v1 \{.*"ev" *: *"session_start"/ { n = 0; r = "none"
                             if (match($0, /"restart" *: *"?[a-z]+/)) { r = substr($0, RSTART, RLENGTH); sub(/.*[:" ]/, "", r) } }
                         /^MESA_METRICS v1 \{/ { n++ } END { print r, n + 0 }'
    }
    starts() { audit_ev "$R" session_start | grep -c .; }
    if ! why=$(wait_xvnc "$R"); then
        record "$name" FAIL "session R did not start: $why" "$(log_tail "$R" 6)"
    elif ! in_session "$R" bash -c 'for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$HOME/data-store/.oubliette/audit.log" ] && exit 0; sleep 1; done; exit 1' 2>/dev/null; then
        record "$name" SKIP "the host directory mounted at ~/data-store is not writable by uid 1000 here: no working-directory copy, nothing to restart on ($(in_session "$R" bash -c 'ls -ldn "$HOME/data-store"' 2>&1 | flat 100))"
    else
        bad=""; said=""
        read -r r0 _ <<<"$(since_start)"
        [ "$r0" = false ] || bad+="the first start says restart '$r0', expected false; "
        # the first session's own beacon, before anything is restarted
        t0=$SECONDS
        while [ "$(since_start | cut -d' ' -f2)" = 0 ] && [ $((SECONDS - t0)) -lt 30 ]; do sleep 3; done
        for round in 1 2; do
            n0=$(starts)
            docker restart -t 20 "$R" >/dev/null 2>&1 || { bad+="docker restart $round failed; "; break; }
            t0=$SECONDS
            while [ "$(starts)" -le "$n0" ] && [ $((SECONDS - t0)) -lt 60 ]; do sleep 2; done
            if [ "$(starts)" -le "$n0" ]; then bad+="restart $round: no new session_start line within 60 s; "; break; fi
            why=$(wait_xvnc "$R") || { bad+="restart $round: $why; "; break; }
            # the beacon prints its first line after one interval (10 s): the same 30 s as the first start gets
            t0=$SECONDS
            while [ "$(since_start | cut -d' ' -f2)" = 0 ] && [ $((SECONDS - t0)) -lt 30 ]; do sleep 3; done
            read -r r m <<<"$(since_start)"
            [ "$r" = true ] || bad+="restart $round: session_start says restart '$r', expected true; "
            [ "$m" -ge 1 ] || bad+="restart $round: no MESA_METRICS line within 30 s of the new session; "
            b=$(beacons "$R" | grep -c .); [ "$b" = 1 ] || { sleep 3; b=$(beacons "$R" | grep -c .); }
            [ "$b" = 1 ] || bad+="restart $round: $b beacon processes, expected 1; "
            [ -z "$(audit_ev "$R" beacon_gone)" ] || bad+="restart $round: a beacon_gone line (the beacon did not start, or was not recognised); "
            [ "$(audit_ev "$R" tamper | grep -acE '"detail" *: *"audit copy blocks on open"')" = 0 ] || bad+="restart $round: a tamper line 'audit copy blocks on open' from an honest stop; "
            said+="restart $round: restart true, $m MESA_METRICS line(s) after $((SECONDS - t0)) s, 1 beacon; "
        done
        # the record of all three sessions: the log, and the copy on the volume
        docker stop -t 20 "$R" >/dev/null 2>&1
        vd=$LOGDIR/restart; mkdir -p "$vd"
        logs "$R" > "$vd/log"
        # the copy is uid 1000's, mode 600 in a directory of mode 700: opened up from inside, then read here
        c="$PFX-restart-read"; CONTAINERS+=("$c")
        docker run --rm --name "$c" --user 1000 --network none ${NOGPU[@]+"${NOGPU[@]}"} -v "$R_STORE:/s" \
            --entrypoint /bin/chmod "$IMAGE" -R a+rwX /s >/dev/null 2>&1
        if cp "$R_STORE/.oubliette/audit.log" "$vd/copy" 2>/dev/null; then
            n=$(grep -acE '^MESA_AUDIT v1 \{.*"ev" *: *"session_start"' "$vd/copy")
            [ "$n" = 3 ] || bad+="the copy on the volume has $n session_start lines, expected 3; "
            verify_audit "$vd/log" "$vd/copy" "$vd/verify.out"; v=$?
            runs=$(grep -ac '^checked ' "$vd/verify.out")
            [ "$v" = 0 ] || bad+="verify-audit.py exits $v on the whole log and the copy ($(grep -a -m1 -E 'MISMATCH|rror' "$vd/verify.out" | flat 160)); "
            [ "$runs" = 3 ] || bad+="verify-audit.py checked $runs forwarder runs, expected 3; "
        else
            bad+="the copy on the host directory could not be read; "
        fi
        n=$(grep -acE '^MESA_AUDIT v1 \{.*"detail" *: *"audit copy blocks on open"' "$vd/log")
        [ "$n" = 0 ] || [[ $bad == *"blocks on open"* ]] || bad+="the last stop logged a tamper line 'audit copy blocks on open'; "
        if [ -z "$bad" ]; then
            record "$name" PASS "first start restart false; ${said}no beacon_gone, no 'audit copy blocks on open'; verify-audit.py exits 0 on the whole log (3 forwarder runs) and the copy on the volume (3 session_start lines)"
        else
            record "$name" FAIL "$bad" "$(grep -a '^MESA_AUDIT v1 {' "$vd/log" 2>/dev/null | grep -aE '"ev" *: *"(session_start|session_stop|beacon_gone|tamper)"' | tail -n 8 | cut -c1-220)"
        fi
    fi
    docker logs "$R" > "$LOGDIR/$R.log" 2>&1; docker rm -f "$R" >/dev/null 2>&1
fi

# =============================================================================== summary
say "Summary ($IMAGE, $MODE, GPU ${GPU:-none})"
printf '%-6s  %-58s  %s\n' RESULT CHECK DETAIL
for i in "${!NAMES[@]}"; do
    printf '%-6s  %-58s  %s\n' "${STATES[$i]}" "${NAMES[$i]}" "$(cut -c1-150 <<<"${DETAILS[$i]}" | head -1)"
done
pass=0; skip=0
for s in ${STATES[@]+"${STATES[@]}"}; do case "$s" in PASS) pass=$((pass + 1)) ;; SKIP) skip=$((skip + 1)) ;; esac; done
echo "logs: $LOGDIR"
echo "${#NAMES[@]} checks: $pass passed, $FAILED failed, $skip skipped, in $((SECONDS / 60)) min $((SECONDS % 60)) s"
if [ "$FAILED" -eq 0 ]; then echo "ALL PASSED"; else echo "$FAILED FAILED"; fi
exit $((FAILED > 250 ? 250 : FAILED))
