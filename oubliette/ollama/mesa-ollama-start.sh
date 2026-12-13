#!/usr/bin/env bash
# mesa-ollama-start — start the local `ollama serve` of the Oubliette agent image.
# Installed over the GPU base's /usr/local/bin/mesa-ollama-start (the shared
# gpu/common/mesa-ollama-start.sh), whose health check needs an HTTP client
# that Oubliette removes.
#
#   mesa-ollama-start            start if needed, wait up to 30 s for the API
#   mesa-ollama-start --no-wait  start if needed and return immediately
#
# Idempotent (exits 0 when a server already answers) and never fails the
# caller: the desktop must start even if Ollama cannot.
#
# This script is where the server's environment is fixed. The base's
# mesa-gpu-entrypoint calls it before the Oubliette startup script runs, so the
# caller's environment is whatever the image ENV and the DE app supplied. The
# server is therefore started under `env -i` with:
#   pinned     OLLAMA_HOST=127.0.0.1:11434   loopback only: the API has no auth
#              OLLAMA_MODELS=/opt/ollama/models   the baked, root-owned store
#              OLLAMA_NOPRUNE=1   startup pruning needs a writable store: without
#                                 it one empty directory in the store makes
#                                 `ollama serve` exit ("remove ...: permission denied")
#              OLLAMA_NO_CLOUD=1  ":cloud" models and web search answer 403
#                                 instead of being forwarded to ollama.com
#   passed on  the tuning and GPU-selection variables listed in PASS below
#   dropped    everything else (proxies, OLLAMA_ORIGINS, OLLAMA_DEBUG and other
#              logging switches, LD_PRELOAD, LD_LIBRARY_PATH, ...).
# The `ollama` wrapper re-runs the CUDA forward-compat probe for `serve`, so
# the server reaches the GPU without the entrypoint's LD_LIBRARY_PATH.
#
# These are the defaults of what ships, not containment: the session user can
# start another server with any environment.
set -u

HOST=127.0.0.1:11434
STORE=/opt/ollama/models
LOG=/tmp/ollama-$(id -u).log
# 65536 keeps qwen3.5:9b 100% on a 16 GB GPU (measured on a Tesla T4: 7.6 GB).
DEFAULT_CONTEXT_LENGTH=65536
PASS="OLLAMA_CONTEXT_LENGTH OLLAMA_FLASH_ATTENTION OLLAMA_KV_CACHE_TYPE OLLAMA_KEEP_ALIVE
OLLAMA_NUM_PARALLEL OLLAMA_MAX_LOADED_MODELS OLLAMA_LOAD_TIMEOUT CUDA_CACHE_MAXSIZE
CUDA_VISIBLE_DEVICES NVIDIA_VISIBLE_DEVICES NVIDIA_DRIVER_CAPABILITIES
MESA_CUDA_COMPAT_DIR MESA_DISABLE_CUDA_COMPAT"

wait=1
[ "${1:-}" = --no-wait ] && wait=0

# GET /api/version over bash's /dev/tcp (the image has no HTTP client). In a
# subshell so a refused connection cannot end this script and the socket
# always closes.
up() {
    (
        exec 3<>"/dev/tcp/${HOST%:*}/${HOST#*:}" || exit 1
        printf 'GET /api/version HTTP/1.0\r\nHost: %s\r\n\r\n' "$HOST" >&3
        ok=1 line=
        while IFS= read -r -t 2 line <&3; do
            case "$line" in *'"version"'*) ok=0 ;; esac
        done
        case "$line" in *'"version"'*) ok=0 ;; esac   # body has no final newline
        exit "$ok"
    ) 2>/dev/null
}

if up; then
    echo "ollama already running on ${HOST}"
    exit 0
fi
if ! command -v ollama >/dev/null 2>&1; then
    echo "ollama is not installed in this image" >&2
    exit 0
fi
if [ ! -d "$STORE/blobs" ]; then
    echo "no baked model store at $STORE; not starting ollama" >&2
    exit 0
fi

server_env=(
    "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    "HOME=${HOME:-/home/kasm-user}"
    "OLLAMA_HOST=$HOST"
    "OLLAMA_MODELS=$STORE"
    "OLLAMA_NOPRUNE=1"
    "OLLAMA_NO_CLOUD=1"
)
: "${OLLAMA_CONTEXT_LENGTH:=$DEFAULT_CONTEXT_LENGTH}"
for name in $PASS; do
    [ -n "${!name:-}" ] && server_env+=("$name=${!name}")
done

# From / so the server does not hold the caller's directory (the image's
# WORKDIR is the ~/data-store volume).
(
    cd / || exit 0
    exec setsid nohup env -i "${server_env[@]}" ollama serve >>"$LOG" 2>&1 < /dev/null
) &

[ "$wait" = 0 ] && exit 0
for _ in $(seq 1 60); do
    if up; then
        echo "ollama up on ${HOST} (log: $LOG)"
        exit 0
    fi
    sleep 0.5
done
echo "ollama did not answer within 30 s; see $LOG" >&2
exit 0
