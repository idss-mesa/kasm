#!/bin/bash
# /etc/mesa/motd-gpu.sh — GPU and local-model panel of the Oubliette agent
# image's landing screen. Installed over the GPU base's file of the same path
# (the shared gpu/common/motd-gpu.sh), which probes Ollama with an HTTP client
# and advertises the base's model-download helper: Oubliette has neither. Run
# it from /etc/motd (motd-oubliette.sh) when it is present.
#
# Shows the GPU, the model baked into the image (/opt/ollama/baked-model,
# written by bake-model.sh) and whether the loopback Ollama server answers.
R=$'\e[0m'
C=$'\e[38;2;45;212;191m'; T=$'\e[38;2;205;217;229m'
M=$'\e[38;2;74;98;114m'; G=$'\e[38;2;74;222;128m'; O=$'\e[38;2;212;113;42m'
kv() { printf '  %s%-7s%s%s%s\n' "$C" "$1" "$T" "$2" "$R"; }

HOST=127.0.0.1:11434
RECORD=/opt/ollama/baked-model

# GET /api/version over bash's /dev/tcp (the image has no HTTP client).
ollama_up() {
    (
        exec 3<>"/dev/tcp/${HOST%:*}/${HOST#*:}" || exit 1
        printf 'GET /api/version HTTP/1.0\r\nHost: %s\r\n\r\n' "$HOST" >&3
        ok=1 line=
        while IFS= read -r -t 1 line <&3; do
            case "$line" in *'"version"'*) ok=0 ;; esac
        done
        case "$line" in *'"version"'*) ok=0 ;; esac
        exit "$ok"
    ) 2>/dev/null
}

# Shells that did not descend from the entrypoint (docker/kubectl exec) may not
# have run the forward-compat probe yet; run it here only to report the state.
if [ -r /etc/profile.d/mesa-gpu-env.sh ]; then
    . /etc/profile.d/mesa-gpu-env.sh
fi

gpus=$(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>/dev/null | sed 's/, / /' | paste -sd ';' -)
if [ -n "$gpus" ]; then
    drv=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -1)
    compat=""
    [ "${MESA_CUDA_COMPAT:-0}" = 1 ] && compat=" · CUDA 13 via forward-compat"
    kv GPU "${gpus//;/ · }"
    kv DRIVER "${drv}${compat}"
else
    printf '  %s%-7s%sno NVIDIA GPU visible: the local model runs on the CPU (slow); launch the app with a GPU%s\n' "$C" GPU "$O" "$R"
fi

model=$(sed -n 's/^model=//p' "$RECORD" 2>/dev/null | head -1)
: "${model:=${OUBLIETTE_MODEL:-}}"
if [ -n "$model" ]; then
    kv MODEL "${model}  ${M}local, baked into the image; no other model can be added${R}"
else
    printf '  %s%-7s%sno baked model record (%s)%s\n' "$C" MODEL "$O" "$RECORD" "$R"
fi
if ollama_up; then
    kv OLLAMA "running on ${HOST}"
elif pgrep -x -r R,S,D ollama.bin >/dev/null 2>&1; then   # -r: not a zombie
    kv OLLAMA "starting on ${HOST}"
else
    kv OLLAMA "stopped (start: mesa-ollama-start)"
fi

monitors=
for m in nvtop nvitop; do
    command -v "$m" >/dev/null 2>&1 && monitors="${monitors:+$monitors / }$m"
done
if command -v mesa-gpu-check >/dev/null 2>&1; then
    printf '  %sGPU diagnostics:%s %smesa-gpu-check%s' "$C" "$R" "$G" "$R"
    [ -n "$monitors" ] && printf '  %s· live monitor: %s%s' "$M" "$monitors" "$R"
    printf '\n'
fi
printf '\n'
