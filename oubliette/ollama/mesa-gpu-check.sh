#!/usr/bin/env bash
# mesa-gpu-check — verify NVIDIA GPU access and the baked local model inside the
# Oubliette agent container. Installed over the GPU base's
# /usr/local/bin/mesa-gpu-check (gpu/common/mesa-gpu-check.sh), which probes
# Ollama with an HTTP client and downloads a test model; Oubliette has no HTTP
# client and its model store is read-only. The driver, CUDA, PyTorch and R torch
# checks are the base's, unchanged.
#
#   mesa-gpu-check           driver, libcuda, CUDA forward-compat, PyTorch / R torch,
#                            Ollama server and the baked model
#   mesa-gpu-check --ollama  also run one prompt on the baked model and confirm
#                            that Ollama placed it on the GPU (first load: ~90 s)
#
# Nothing here downloads or changes a model. App-specific checks (e.g.
# OpenGL/VirtualGL on the KASM desktop) live in /etc/mesa/gpu-check.d/*.sh and
# use the ok/bad/warn/info helpers below. Exit 0 = no failed checks. Useful
# first step when a DE tool was launched without a GPU (tool needs min_gpus >= 1).
set -u
ollama_test=0
[ "${1:-}" = --ollama ] && ollama_test=1

PASS=0 FAIL=0 WARN=0
ok()   { printf '  \e[32m[PASS]\e[0m %s\n' "$*"; PASS=$((PASS + 1)); }
bad()  { printf '  \e[31m[FAIL]\e[0m %s\n' "$*"; FAIL=$((FAIL + 1)); }
warn() { printf '  \e[33m[WARN]\e[0m %s\n' "$*"; WARN=$((WARN + 1)); }
info() { printf '  [INFO] %s\n' "$*"; }
hdr()  { printf '\n\e[1m== %s\e[0m\n' "$*"; }

. /etc/profile.d/mesa-gpu-env.sh 2>/dev/null || true

hdr "GPU devices and host driver"
host_drv=$(sed -nE 's/.*Kernel Module( for [a-z0-9_]+)?[[:space:]]+([0-9]+\.[0-9.]+).*/\2/p' /proc/driver/nvidia/version 2>/dev/null | head -1)
have_gpu=0
if nvidia-smi -L >/dev/null 2>&1; then
    have_gpu=1
    nvidia-smi --query-gpu=index,name,memory.total,driver_version --format=csv,noheader | sed 's/^/  /'
    ok "nvidia-smi sees $(nvidia-smi -L | wc -l) GPU(s); host driver ${host_drv:-?}"
elif [ -e /dev/nvidiactl ]; then
    bad "nvidia-smi failed: $(nvidia-smi 2>&1 | head -1)"
else
    bad "no NVIDIA GPU in this container (DE tool not GPU-enabled? it needs min_gpus >= 1; locally use docker run --gpus)"
fi
info "NVIDIA_DRIVER_CAPABILITIES=${NVIDIA_DRIVER_CAPABILITIES:-unset}  NVIDIA_VISIBLE_DEVICES=${NVIDIA_VISIBLE_DEVICES:-unset}"

hdr "CUDA driver library"
libcuda=$(ldconfig -p 2>/dev/null | awk '/libcuda\.so\.1 /{print $NF; exit}')
if [ -n "$libcuda" ]; then
    real=$(readlink -f "$libcuda")
    info "libcuda.so.1 -> $real"
    if [ -n "$host_drv" ]; then
        case "$real" in
            *"libcuda.so.$host_drv") ok "libcuda.so.1 is the host driver's ($host_drv), injected by the NVIDIA runtime" ;;
            */compat/*) warn "libcuda.so.1 resolves into a compat directory via ldconfig (toolkit auto-mount)" ;;
            *) bad "libcuda.so.1 ($real) is not the host driver $host_drv: driver userspace is baked into the image" ;;
        esac
    fi
elif [ "$have_gpu" = 1 ]; then
    bad "no libcuda.so.1 in the linker cache (NVIDIA_DRIVER_CAPABILITIES lacks 'compute'?)"
fi
if command -v cuda-probe >/dev/null 2>&1 && [ "$have_gpu" = 1 ]; then
    native=$(env -u LD_LIBRARY_PATH cuda-probe 2>&1)
    info "host driver:      $native"
    effective=$(cuda-probe 2>&1) && ok "CUDA usable: $effective" || bad "CUDA not usable: $effective"
    if [ "${MESA_CUDA_COMPAT:-0}" = 1 ]; then
        info "CUDA forward-compat ON ($MESA_CUDA_COMPAT_DIR): host driver predates R580, CUDA 13 software runs through the compat driver"
    else
        info "CUDA forward-compat off (host driver is R580+, compat unsupported on this GPU, or MESA_DISABLE_CUDA_COMPAT=1)"
    fi
fi

py=${MESA_TORCH_PYTHON:-}
if [ -z "$py" ]; then
    for c in /opt/conda/envs/pytorch/bin/python /opt/conda/bin/python /opt/r-python/bin/python; do
        [ -x "$c" ] && "$c" -c 'import torch' >/dev/null 2>&1 && { py=$c; break; }
    done
fi
if [ -n "$py" ] && [ -x "$py" ]; then
    hdr "PyTorch"
    out=$(timeout 300 "$py" - 2>&1 <<'EOF'
import time, torch
print(f"torch {torch.__version__} (CUDA {torch.version.cuda}, cuDNN {torch.backends.cudnn.version()})", end="")
assert torch.cuda.is_available(), "torch.cuda.is_available() is False"
dev = torch.cuda.get_device_name(0)
cap = "".join(map(str, torch.cuda.get_device_capability(0)))
a = torch.randn(4096, 4096, device="cuda", dtype=torch.float16)
b = a @ a  # warm-up: cuBLAS handle/workspace setup is not throughput
torch.cuda.synchronize(); t = time.time()
for _ in range(20):
    b = a @ a
torch.cuda.synchronize(); dt = time.time() - t
x = torch.randn(8, 3, 224, 224, device="cuda", requires_grad=True)
torch.nn.Conv2d(3, 16, 3).cuda()(x).sum().backward()  # cuDNN forward + backward
print(f" on {dev} sm_{cap}: fp16 matmul ~{20 * 2 * 4096**3 / dt / 1e12:.1f} TFLOPS, cuDNN conv ok")
EOF
    )
    if [ $? -eq 0 ]; then ok "$out"; elif [ "$have_gpu" = 1 ]; then bad "$py: $(printf '%s' "$out" | tail -1)"; else warn "$py: $(printf '%s' "$out" | tail -1)"; fi
elif ! command -v Rscript >/dev/null 2>&1; then
    hdr "PyTorch"
    info "no Python environment with torch found (set MESA_TORCH_PYTHON)"
fi

if command -v Rscript >/dev/null 2>&1 && Rscript -e 'quit(status = !requireNamespace("torch", quietly = TRUE))' >/dev/null 2>&1; then
    hdr "R torch"
    out=$(timeout 300 Rscript -e 'suppressMessages(library(torch)); stopifnot(cuda_is_available()); x <- torch_randn(2048, 2048, device = "cuda"); invisible((x %*% x)$sum()$item()); cat(sprintf("R torch %s: CUDA available, %d device(s), cuDNN %s", as.character(packageVersion("torch")), cuda_device_count(), as.character(backends_cudnn_version())))' 2>&1)
    if [ $? -eq 0 ]; then ok "$(printf '%s' "$out" | tail -1)"; elif [ "$have_gpu" = 1 ]; then bad "R torch: $(printf '%s' "$out" | tail -2 | tr '\n' ' ')"; else warn "R torch: no GPU"; fi
fi

hdr "Ollama (local model only)"
# The policy endpoint and store, whatever this shell's environment says.
OLLAMA_HOST=127.0.0.1:11434
export OLLAMA_HOST
model=$(sed -n 's/^model=//p' /opt/ollama/baked-model 2>/dev/null | head -1)
: "${model:=${OUBLIETTE_MODEL:-}}"
# GET /api/version over bash's /dev/tcp (the image has no HTTP client).
ollama_up() {
    (
        exec 3<>"/dev/tcp/${OLLAMA_HOST%:*}/${OLLAMA_HOST#*:}" || exit 1
        printf 'GET /api/version HTTP/1.0\r\nHost: %s\r\n\r\n' "$OLLAMA_HOST" >&3
        up=1 line=
        while IFS= read -r -t 3 line <&3; do
            case "$line" in *'"version"'*) up=0 ;; esac
        done
        case "$line" in *'"version"'*) up=0 ;; esac
        exit "$up"
    ) 2>/dev/null
}
if ! command -v ollama >/dev/null 2>&1; then
    info "ollama not installed"
elif ! ollama_up; then
    if [ "$ollama_test" = 1 ]; then
        bad "ollama server not running on $OLLAMA_HOST (see /tmp/ollama-*.log; start it with mesa-ollama-start)"
    else
        warn "ollama server not running on $OLLAMA_HOST: start it with mesa-ollama-start"
    fi
else
    ok "ollama $(ollama --version 2>/dev/null | awk 'END {print $NF}') serving on $OLLAMA_HOST"
    # newest server log first: a container can hold logs from servers run as different users
    compute='' cloud=''
    # shellcheck disable=SC2045  # /tmp/ollama-<uid>.log names never contain spaces
    for f in $(ls -t /tmp/ollama-*.log 2>/dev/null); do
        compute=$(grep -h 'msg="inference compute"' "$f" | tail -1)
        cloud=$(grep -ho 'Ollama cloud disabled: [a-z]*' "$f" | tail -1)
        [ -n "$compute" ] && break
    done
    case "$compute" in
        *library=CUDA*) ok "ollama GPU backend: $(printf '%s' "$compute" | grep -oE '(library|name|driver|libdirs|total)=("[^"]*"|[^ ]*)' | tr '\n' ' ')" ;;
        *library=Vulkan*) warn "ollama is using Vulkan, not CUDA: $(printf '%s' "$compute" | grep -oE '(name|total)=("[^"]*"|[^ ]*)' | tr '\n' ' ')" ;;
        *library=cpu*) if [ "$have_gpu" = 1 ]; then bad "ollama found no usable GPU (runs on CPU): $(grep -h 'driver too old' /tmp/ollama-*.log 2>/dev/null | tail -1)"; else info "ollama runs on CPU (no GPU)"; fi ;;
        *) info "no 'inference compute' line in /tmp/ollama-*.log yet" ;;
    esac
    case "$cloud" in
        *true) ok "ollama cloud models and web search are disabled (server log)" ;;
        *false) bad "this ollama server was started without OLLAMA_NO_CLOUD=1: stop it and run mesa-ollama-start" ;;
        *) info "no 'Ollama cloud disabled' line in /tmp/ollama-*.log (server not started by mesa-ollama-start?)" ;;
    esac
    if [ -z "$model" ]; then
        bad "no baked model record (/opt/ollama/baked-model) and OUBLIETTE_MODEL is unset"
    elif ollama list 2>/dev/null | awk -v m="$model" 'NR > 1 && $1 == m {found = 1} END {exit !found}'; then
        ok "baked model $model is listed ($(sed -n 's/^digest=sha256:\(.\{12\}\).*/\1/p' /opt/ollama/baked-model 2>/dev/null | head -1))"
        if [ "$ollama_test" = 1 ]; then
            info "running a prompt on $model (the first load reads ~7 GB) ..."
            # --think=false is rejected by models without a thinking mode: retry without it
            if timeout 900 ollama run "$model" --think=false 'Reply with one word: hello' >/dev/null 2>&1 \
                || timeout 900 ollama run "$model" 'Reply with one word: hello' >/dev/null 2>&1; then
                # `ollama ps` row: NAME ID SIZE(2 fields) PROCESSOR(2 fields) CONTEXT ...
                proc=$(ollama ps 2>/dev/null | awk -v m="$model" '$1 == m {for (i = 1; i <= NF; i++) if ($i ~ /GPU|CPU/) {print $(i-1), $i ", context " $(i+1); exit}}')
                case "$proc" in "100% GPU"*) ok "$model ran ${proc/GPU/on the GPU}" ;; *) if [ "$have_gpu" = 1 ]; then bad "$model placement: ${proc:-unknown}: part of it runs on the CPU"; else info "$model placement: ${proc:-unknown}"; fi ;; esac
            else
                bad "could not run $model (see /tmp/ollama-*.log)"
            fi
        fi
    else
        bad "baked model $model is not listed by the server on $OLLAMA_HOST (was it started with OLLAMA_MODELS=/opt/ollama/models? use mesa-ollama-start)"
    fi
fi

for hook in /etc/mesa/gpu-check.d/*.sh; do
    # shellcheck source=/dev/null
    [ -r "$hook" ] && . "$hook"
done

printf '\n== Summary: %d passed, %d warnings, %d failed\n' "$PASS" "$WARN" "$FAIL"
[ "$FAIL" -eq 0 ]
