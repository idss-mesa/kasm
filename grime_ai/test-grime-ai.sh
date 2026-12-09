#!/usr/bin/env bash
# grime_ai/test-grime-ai.sh IMAGE [gpu] — smoke test for the GRIME AI Ubuntu Desktop images.
#
#   GRIME_VERSION=<v>  expected grime-ai version (default 2.2.4.5)
#   GPU=<index>|all    device for the gpu mode (default 0)
#   TIMEOUT=<s>        max wait for the desktop to answer (default 300)
#
#   T1 static   as uid 1000: grime-ai is the expected version; torch, sam2,
#               ultralytics import; SAM2.1 checkpoints and YOLO11 weights are
#               baked in; icons and menu entries exist and validate; the desktop's
#               python3 is still the system one (vnc_startup.sh needs `crypt`)
#   T2 torch    a SAM2.1 tiny model loads its checkpoint and runs one forward pass
#               (gpu mode: on CUDA, in the launcher's CUDA env)
#   T3 desktop  VICE-like start (--user 1000, default entrypoint): KasmVNC answers
#               on 6901, then `grime-ai` started in the XFCE session is still
#               running after 60 s and has mapped a window; the base image's
#               metrics beacon (mesa-metrics.sh) prints MESA_METRICS lines to the
#               container log and runs exactly once, as uid 1000
#
# Exits non-zero if any test fails. Containers are always removed.
set -uo pipefail

IMAGE=${1:?usage: test-grime-ai.sh IMAGE [gpu]}
MODE=${2:-cpu}
GRIME_VERSION=${GRIME_VERSION:-2.2.4.5}
GPU=${GPU:-0}
TIMEOUT=${TIMEOUT:-300}
APP_PORT=6901
if [ "$GPU" = all ]; then GPUS=all; else GPUS="device=$GPU"; fi
GPU_ARGS=()
if [ "$MODE" = gpu ]; then GPU_ARGS=(--gpus "$GPUS"); fi
NAME="grime-ai-test-$$"

cleanup() { docker rm -f "$NAME" >/dev/null 2>&1; }
trap cleanup EXIT
trap 'exit 130' INT TERM

FAILED=0
record() { printf '[%s] %s: %s\n' "$2" "$1" "$3"; [ "$2" = PASS ] || FAILED=$((FAILED + 1)); }
say() { printf '\n\e[1m== %s\e[0m\n' "$*"; }
# the running metrics beacons in $NAME as "uid pid" lines. Only the beacon's own
# /bin/sh counts: its short-lived $(...) subshells share its command line, so every
# match whose parent is itself a beacon is left out
beacons() {
    docker top "$NAME" -eo uid,pid,ppid,args | awk 'NR > 1 && $4 == "/bin/sh" && $5 == "/usr/local/bin/mesa-metrics.sh" {
        u[$2] = $1; pp[$2] = $3 } END { for (k in pp) if (!(pp[k] in pp)) print u[k], k }'
}

echo "Image: $IMAGE   mode: $MODE   expected grime-ai: $GRIME_VERSION"
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "image $IMAGE not found" >&2; exit 2; }

# ---------------------------------------------------------------- T1 static
say "T1 static"
if out=$(docker run --rm -i --user 1000 -e GRIME_VERSION="$GRIME_VERSION" --entrypoint bash "$IMAGE" -s 2>&1 <<'EOF'
set -eu
py=/opt/grimeai/bin/python
v=$($py -c "from importlib.metadata import version; print(version('grime-ai'))")
[ "$v" = "$GRIME_VERSION" ] || { echo "grime-ai $v, expected $GRIME_VERSION"; exit 11; }
$py -c "import torch, torchvision, sam2, ultralytics, PyQt5.QtWebEngineWidgets, GRIME_AI, SAGE; print('torch', torch.__version__, 'cuda build', torch.version.cuda)"
sam2_dir=$($py -c "import sam2, os; print(os.path.dirname(sam2.__file__))")
for f in tiny small base_plus large; do test -s "$sam2_dir/checkpoints/sam2.1_hiera_$f.pt" || { echo "missing SAM2.1 $f"; exit 12; }; done
yolo_dir=$($py -c "import ultralytics, os; print(os.path.dirname(ultralytics.__file__))")
for f in n s m l; do test -s "$yolo_dir/assets/yolo11$f.pt" || { echo "missing yolo11$f"; exit 13; }; done
for f in grime-ai grime-ai-sage; do test -s "/usr/share/icons/hicolor/256x256/apps/$f.png" || { echo "missing icon $f"; exit 14; }; done
for f in /usr/share/applications/grime-ai*.desktop /home/kasm-user/Desktop/grime-ai.desktop; do
    test -r "$f" || { echo "missing $f"; exit 15; }
    if command -v desktop-file-validate >/dev/null; then desktop-file-validate "$f" || exit 15; fi
done
test -x /usr/local/bin/grime-ai && test -x /usr/local/bin/grime-ai-sage
[ "$(command -v python3)" = /usr/bin/python3 ] || { echo "python3 on PATH is $(command -v python3)"; exit 16; }
python3 -c "import crypt" 2>/dev/null || { echo "system python3 has no crypt"; exit 17; }
/etc/motd >/dev/null
# agents: base servers kept, vice-app-integrator added, MESA docs instructions present
for s in irods mesa formation filesystem vice-app-integrator; do
    grep -q "\"$s\"" ~/.claude.json && grep -q "\"$s\"" ~/.config/opencode/opencode.json && \
        grep -q "\"$s\"" ~/.gemini/config/mcp_config.json && grep -Eq "^\[mcp_servers\.\"?$s\"?\]" ~/.codex/config.toml || \
        { echo "MCP server $s not registered with every agent"; exit 19; }
done
for f in ~/.claude/CLAUDE.md ~/.codex/AGENTS.md ~/.config/opencode/AGENTS.md ~/.gemini/GEMINI.md; do
    grep -q 'idss-mesa.github.io/docs/llms.txt' "$f" || { echo "$f missing llms.txt"; exit 20; }
done
vice-app-integrator --version
if vice-app-integrator-mcp </dev/null 2>/tmp/via.err; then echo "MCP wrapper started without credentials"; exit 21; fi
grep -q vice-integrator-login /tmp/via.err || { echo "no credentials hint"; exit 21; }
init='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}'
list='{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
n=$( { printf '%s\n' "$init"; sleep 1; printf '%s\n{"jsonrpc":"2.0","method":"notifications/initialized"}\n' ""; printf '%s\n' "$list"; sleep 2; } | \
    VICE_INTEGRATOR_USERNAME=test VICE_INTEGRATOR_PASSWORD=test timeout 20 vice-app-integrator-mcp 2>/dev/null | \
    /opt/grimeai/bin/python -c 'import sys,json
for l in sys.stdin:
    try: m=json.loads(l)
    except ValueError: continue
    if m.get("id")==2: print(len(m["result"]["tools"]))') || true
[ "${n:-0}" -gt 20 ] || { echo "vice-app-integrator MCP tools/list returned '${n:-nothing}'"; exit 22; }
echo "vice-app-integrator MCP: $n tools"
bad=$(find /home/kasm-user -xdev ! -uid 1000 2>/dev/null | head -3)
[ -z "$bad" ] || { echo "not owned by kasm-user: $bad"; exit 18; }
echo "grime-ai $v; checkpoints, weights, icons, launchers OK"
EOF
); then record static PASS "$(echo "$out" | tail -3 | paste -sd ';' -)"; else record static FAIL "$out"; fi

# ---------------------------------------------------------------- T2 torch
say "T2 SAM2.1 forward pass ($MODE)"
if out=$(docker run --rm -i --user 1000 ${GPU_ARGS[@]+"${GPU_ARGS[@]}"} -e MODE="$MODE" --entrypoint bash "$IMAGE" -s 2>&1 <<'EOF'
set -eu
if [ -r /etc/profile.d/mesa-gpu-env.sh ]; then . /etc/profile.d/mesa-gpu-env.sh; fi
export LD_LIBRARY_PATH="/opt/grimeai/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
/opt/grimeai/bin/python - <<'PY'
import os, torch, sam2
from sam2.build_sam import build_sam2
from sam2.sam2_image_predictor import SAM2ImagePredictor
import numpy as np
want_gpu = os.environ["MODE"] == "gpu"
if want_gpu:
    assert torch.cuda.is_available(), "torch.cuda.is_available() is False"
    print("GPU:", torch.cuda.get_device_name(0), "compat:", os.environ.get("MESA_CUDA_COMPAT", "-"))
dev = "cuda" if want_gpu else "cpu"
ckpt = os.path.join(os.path.dirname(sam2.__file__), "checkpoints", "sam2.1_hiera_tiny.pt")
model = build_sam2("configs/sam2.1/sam2.1_hiera_t.yaml", ckpt, device=dev)
pred = SAM2ImagePredictor(model)
img = (np.random.rand(512, 512, 3) * 255).astype(np.uint8)
with torch.inference_mode():
    pred.set_image(img)
    masks, scores, _ = pred.predict(point_coords=np.array([[256, 256]]), point_labels=np.array([1]))
print("SAM2.1 tiny on", dev, "masks", masks.shape, "torch", torch.__version__)
PY
EOF
); then record torch PASS "$(echo "$out" | tail -3 | paste -sd ';' -)"; else record torch FAIL "$(echo "$out" | tail -15)"; fi

# ---------------------------------------------------------------- T3 desktop
say "T3 desktop + GRIME-AI GUI"
docker run -d --name "$NAME" --user 1000 --shm-size=1g ${GPU_ARGS[@]+"${GPU_ARGS[@]}"} \
    -e VNC_PW="grime-test-$RANDOM" -e IPLANT_USER=grime-test -p "127.0.0.1::$APP_PORT" "$IMAGE" >/dev/null
port=$(docker port "$NAME" "$APP_PORT/tcp" | head -1 | awk -F: '{print $NF}')
code=000 t0=$SECONDS
while [ $((SECONDS - t0)) -lt "$TIMEOUT" ]; do
    [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" = true ] || break
    code=$(curl -ks -m 5 -o /dev/null -w '%{http_code}' "https://127.0.0.1:$port/")
    case "$code" in 200|401) break ;; esac
    sleep 3
done
case "$code" in
    200|401)
        sleep 20   # let XFCE finish starting
        docker exec -u 1000 -e DISPLAY=:1 -d "$NAME" bash -c 'grime-ai > /tmp/grime-ai.log 2>&1'
        sleep 60
        if out=$(docker exec -u 1000 -e DISPLAY=:1 "$NAME" bash -c '
            pgrep -f "/opt/grimeai/bin/grime-ai" >/dev/null || { echo "grime-ai exited:"; tail -30 /tmp/grime-ai.log; exit 1; }
            if command -v xwininfo >/dev/null; then
                xwininfo -root -tree | grep "\"GRIME AI [0-9]" | head -1 | grep . || { echo "no GRIME-AI main window"; tail -30 /tmp/grime-ai.log; exit 1; }
            fi' 2>&1); then
            record desktop PASS "KasmVNC $code; grime-ai running after 60 s: $(echo "$out" | head -1 | sed 's/^ *//' | cut -c1-120)"
        else
            record desktop FAIL "$out"
        fi
        # the metrics beacon comes with the base image's vnc_startup.sh (nothing in
        # grime_ai/ starts it): a MESA_METRICS line on the container log (one every
        # 10 s; poll up to 30 s) and exactly one beacon (one retry), as uid 1000
        line="" t1=$SECONDS
        while :; do
            line=$(docker logs "$NAME" 2>&1 | grep -a '^MESA_METRICS v1 {' | tail -1)
            [ -z "$line" ] && [ $((SECONDS - t1)) -lt 30 ] || break
            sleep 3
        done
        b=$(beacons); n=$(printf '%s\n' "$b" | grep -c .)
        [ "$n" = 1 ] || { sleep 3; b=$(beacons); n=$(printf '%s\n' "$b" | grep -c .); }
        if [ -z "$line" ]; then
            record beacon FAIL "no '^MESA_METRICS v1 {' line in docker logs within 30 s (base image without the beacon? make pull-base)"
        elif [ "$n" != 1 ]; then
            record beacon FAIL "$n beacon processes, expected exactly 1 (uid pid: $(printf '%s\n' "$b" | paste -sd ';' -))"
        elif [ "${b%% *}" != 1000 ]; then
            record beacon FAIL "the beacon runs as uid ${b%% *}, expected 1000"
        else
            record beacon PASS "MESA_METRICS v1 lines on the container log; 1 beacon, uid 1000"
        fi ;;
    *) record desktop FAIL "KasmVNC did not answer (last code $code); $(docker logs --tail 20 "$NAME" 2>&1)" ;;
esac

echo
if [ "$FAILED" -eq 0 ]; then echo "ALL PASSED"; else echo "$FAILED FAILED"; fi
exit "$FAILED"
