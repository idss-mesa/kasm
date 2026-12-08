# syntax=docker/dockerfile:1
# GRIME AI Ubuntu Desktop — GRIME-AI (https://github.com/GRIME-Lab/GRIME-AI)
# on the MESA KASM Ubuntu desktop. One Dockerfile, two images:
#
#   CPU: BASE_IMAGE=harbor.cyverse.org/vice/mesa-kasm:latest  PYTORCH_SPEC=pytorch=2.8.*=cpu*
#   GPU: BASE_IMAGE=harbor.cyverse.org/vice/mesa-kasm:gpu     PYTORCH_SPEC=pytorch=2.8.*=cuda129*
#
# See grime_ai/Makefile (`make build` / `make build-gpu`) and grime_ai/README.md.
ARG BASE_IMAGE=harbor.cyverse.org/vice/mesa-kasm:latest
FROM ${BASE_IMAGE}

ARG GRIME_VERSION=2.2.4.5
LABEL org.label-schema.name="CyVerse VICE GRIME AI Ubuntu Desktop" \
      org.label-schema.description="GRIME-AI ${GRIME_VERSION} (ground-based time-lapse imagery: acquisition, ROI analysis, SAM2/YOLO/SegFormer) on the MESA KASM Ubuntu 24.04 desktop for CyVerse VICE" \
      org.label-schema.url="https://gaugecam.org/grime-ai-details/" \
      org.label-schema.vcs-url="https://github.com/idss-mesa/kasm" \
      org.label-schema.vendor="CyVerse" \
      org.label-schema.version="${GRIME_VERSION}" \
      org.label-schema.schema-version="1.0.0"

USER root
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# micromamba (pinned + sha256), used only to build the GRIME-AI env; it stays at
# /usr/local/bin/micromamba so users can add packages to their own envs.
ARG MICROMAMBA_VERSION=2.10.0-0
ARG MICROMAMBA_SHA256=701f39c06f8e6a670a0e186c8479b9e5c0502a2f0cda6cef65d83bdd2875e8bd
RUN curl -fsSL -o /usr/local/bin/micromamba \
        "https://github.com/mamba-org/micromamba-releases/releases/download/${MICROMAMBA_VERSION}/micromamba-linux-64" && \
    echo "${MICROMAMBA_SHA256}  /usr/local/bin/micromamba" | sha256sum -c - && \
    chmod 755 /usr/local/bin/micromamba && micromamba --version

# GRIME-AI from the grimelab conda channel (its published install route), Python
# 3.12 as in upstream's recipe/docker/Dockerfile. PYTORCH_SPEC picks the CPU or
# CUDA 12.9 build of pytorch 2.8 (grime-ai pins 2.8.*; conda-forge has no 12.6
# build). On pre-R575 hosts (e.g. R535) it runs through the :gpu base's
# probe-gated cuda-compat, which the launcher sources (tested on a T4, R535).
# CONDA_OVERRIDE_CUDA lets the solver pick CUDA builds on a build
# host without a GPU. /opt/grimeai is NOT on ENV PATH: its python would shadow
# the system python3 that vnc_startup.sh needs; the launchers below put it first
# only for GRIME-AI itself.
ARG PYTORCH_SPEC="pytorch=2.8.*=cpu*"
ARG CONDA_OVERRIDE_CUDA=""
RUN CONDA_OVERRIDE_CUDA="${CONDA_OVERRIDE_CUDA}" MAMBA_ROOT_PREFIX=/tmp/mamba \
    micromamba create -q -y -p /opt/grimeai -c grimelab -c conda-forge --strict-channel-priority \
        "grimelab::grime-ai=${GRIME_VERSION}" python=3.12 "${PYTORCH_SPEC}" && \
    micromamba clean -q -y -a && rm -rf /tmp/mamba && \
    /opt/grimeai/bin/python -c "import torch, torchvision, sam2, ultralytics; from importlib.metadata import version as v; print('grime-ai', v('grime-ai'), 'torch', torch.__version__, 'cuda', torch.version.cuda, 'torchvision', torchvision.__version__)" && \
    test "$(/opt/grimeai/bin/python -c "from importlib.metadata import version; print(version('grime-ai'))")" = "${GRIME_VERSION}"

# Model weights baked in, as upstream's Docker image does: SAM2.1 checkpoints
# (tiny/small/base_plus/large, sha256-verified against Hugging Face by the
# script) into the sam2 package, YOLO11 n/s/m/l into ultralytics/assets.
# Without them GRIME-AI's segmentation tools do not run.
RUN /opt/grimeai/bin/python /opt/grimeai/bin/download-sam2-checkpoints 2>&1 | tr '\r' '\n' | grep -v '^Downloading\.\.\.' && \
    /opt/grimeai/bin/python /opt/grimeai/bin/download-yolo11-models 2>&1 | tr '\r' '\n' | grep -v '^Downloading\.\.\.' && \
    sam2_dir=$(/opt/grimeai/bin/python -c "import sam2, os; print(os.path.dirname(sam2.__file__))") && \
    test -s "$sam2_dir/checkpoints/sam2.1_hiera_large.pt" && \
    yolo_dir=$(/opt/grimeai/bin/python -c "import ultralytics, os; print(os.path.dirname(ultralytics.__file__))") && \
    test -s "$yolo_dir/assets/yolo11l.pt"

# Menu icons: GTK menus want PNGs, the package ships .ico files
RUN mkdir -p /usr/share/icons/hicolor/256x256/apps && \
    /opt/grimeai/bin/python - <<'EOF'
import os, GRIME_AI, SAGE
from PIL import Image
out = "/usr/share/icons/hicolor/256x256/apps"
for pkg, rel, name in ((GRIME_AI, "resources/app_icons/GRIME-AI Logo.ico", "grime-ai"),
                       (SAGE, "resources/sage_logo.ico", "grime-ai-sage")):
    src = os.path.join(os.path.dirname(pkg.__file__), rel)
    im = Image.open(src)
    if hasattr(im, "ico"):  # largest frame of the .ico
        im = im.ico.getimage(max(im.ico.sizes()))
    im.convert("RGBA").resize((256, 256)).save(os.path.join(out, name + ".png"))
    print("icon", name, "<-", src)
EOF

# vice-app-integrator (https://github.com/tyson-swetnam/vice-app-integrator), the
# VICE app builder MCP server, built from a pinned commit with the base image's
# Go (the only release, v0.1.0, is older than main). The repo is private, so the
# source comes in as a separate build context: `make via-src` exports exactly
# this commit from a local clone with `git archive` (no uncommitted edits, no
# .git, no token in the build) and writes the commit to VIA_COMMIT, checked here.
ARG VICE_APP_INTEGRATOR_COMMIT=c4947f3ad338aad10955586ff9472720cc814638
RUN --mount=type=bind,from=via-src,target=/src/via \
    test "$(cat /src/via/VIA_COMMIT)" = "${VICE_APP_INTEGRATOR_COMMIT}" && \
    cp -a /src/via /tmp/via && cd /tmp/via && \
    CGO_ENABLED=0 GOFLAGS=-mod=readonly GOPATH=/tmp/go GOCACHE=/tmp/go-cache GOTOOLCHAIN=local \
        /usr/local/go/bin/go build -trimpath \
        -ldflags "-s -w -X main.version=main-${VICE_APP_INTEGRATOR_COMMIT:0:7}" \
        -o /usr/local/bin/vice-app-integrator ./cmd/vice-app-integrator && \
    cd / && rm -rf /tmp/via /tmp/go /tmp/go-cache && \
    /usr/local/bin/vice-app-integrator --version

# Agents: vice-app-integrator registered with Claude Code, Codex, OpenCode and
# Antigravity next to the base's irods / irods-auth / mesa / formation /
# filesystem servers; MESA docs (llms.txt) and GRIME-AI notes as each agent's
# user-level instructions file.
COPY --chmod=755 agents/vice-app-integrator-mcp.sh /usr/local/bin/vice-app-integrator-mcp
COPY --chmod=755 agents/vice-integrator-login.sh /usr/local/bin/vice-integrator-login
COPY --chmod=644 agents/MESA-AGENTS.md /etc/mesa/MESA-AGENTS.md
RUN --mount=type=bind,source=agents/patch-agent-configs.py,target=/tmp/patch-agent-configs.py \
    python3 /tmp/patch-agent-configs.py && \
    for f in .claude/CLAUDE.md .codex/AGENTS.md .config/opencode/AGENTS.md .gemini/GEMINI.md; do \
        install -D -m 644 -o 1000 -g 1000 /etc/mesa/MESA-AGENTS.md "/home/kasm-user/$f"; \
    done

# Launchers, menu entries and a desktop shortcut
COPY --chmod=755 grime-ai-launch.sh /usr/local/bin/grime-ai-launch
RUN ln -s grime-ai-launch /usr/local/bin/grime-ai && \
    ln -s grime-ai-launch /usr/local/bin/grime-ai-sage
COPY --chmod=644 applications/*.desktop /usr/share/applications/
RUN install -d -o 1000 -g 1000 /home/kasm-user/Desktop && \
    install -m 755 -o 1000 -g 1000 /usr/share/applications/grime-ai.desktop /home/kasm-user/Desktop/grime-ai.desktop && \
    gtk-update-icon-cache -q -f /usr/share/icons/hicolor 2>/dev/null || true

COPY --chmod=755 motd-grime-ai.sh /etc/mesa/motd-grime-ai.sh
RUN mkdir -p /etc/mesa && \
    if [ -e /etc/mesa/motd-base ]; then \
        printf '\n/etc/mesa/motd-grime-ai.sh\n' >> /etc/motd; \
    else \
        mv /etc/motd /etc/mesa/motd-base && \
        printf '#!/bin/bash\n/etc/mesa/motd-base\n/etc/mesa/motd-grime-ai.sh\n' > /etc/motd && chmod 755 /etc/motd; \
    fi

# Importing ultralytics as root above wrote ~/.config/Ultralytics (HOME is
# kasm-user's) root-owned; drop it so it is recreated by the user, and make sure
# nothing else in the home is left root-owned (only touches non-1000 files).
RUN rm -rf /home/kasm-user/.config/Ultralytics && \
    find /home/kasm-user -xdev ! -uid 1000 -exec chown -h 1000:1000 {} +

USER kasm-user
WORKDIR /home/kasm-user/data-store
