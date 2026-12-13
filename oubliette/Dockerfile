# syntax=docker/dockerfile:1
# KASM Ubuntu Oubliette — a monitored, watermarked, locked-down MESA KASM desktop
# for work with protected data (PHI) on CyVerse VICE. One Dockerfile, two images:
#
#   user : BASE_IMAGE=mesa-kasm:latest  OUBLIETTE_VARIANT=user   no AI agents
#   agent: BASE_IMAGE=mesa-kasm:gpu     OUBLIETTE_VARIANT=agent  Claude Code, Codex and
#          OpenCode on a model baked into the image and served on loopback only
#
# Build only through the Makefile (`make build` / `make build-agent`): it pins
# the base by digest and supplies the `sandbox` build context that carries
# ../sandbox/mesa-sandbox-lockdown.sh. See README.md, and PLATFORM.md for what
# the platform has to do before this is an enclave: the image cannot block
# network egress or Data Store transfers.
ARG BASE_IMAGE=harbor.cyverse.org/vice/mesa-kasm:latest

# oubliette-init: the static entrypoint that replaces the launch environment
FROM ubuntu:24.04 AS init-build
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev && rm -rf /var/lib/apt/lists/*
COPY --chmod=644 oubliette-init.c /src/oubliette-init.c
RUN gcc -O2 -Wall -Wextra -Werror -static -o /oubliette-init-user /src/oubliette-init.c && \
    gcc -O2 -Wall -Wextra -Werror -static -DOUBLIETTE_AGENT -o /oubliette-init-agent /src/oubliette-init.c

# The Makefile passes the base as repo@sha256:digest
# hadolint ignore=DL3006
FROM ${BASE_IMAGE}

# A build argument is part of the cache key of every RUN below its ARG line.
# Only what the download steps need is declared here; the version, tag and
# session limit come after them, so a new image revision reuses the venv,
# snoopy and model layers and does not pull 6.5 GB again.
ARG BASE_IMAGE
ARG OUBLIETTE_VARIANT=user
# agent variant: the model baked into the image, and the digest it must have
ARG OLLAMA_MODEL=qwen3.5:9b
ARG OLLAMA_MODEL_DIGEST=""

USER root
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN case "${OUBLIETTE_VARIANT}" in user|agent) ;; *) echo "OUBLIETTE_VARIANT must be user or agent" >&2; exit 1 ;; esac

# ---- 1. things that need the network: do them before it is switched off --------

# Analysis Python (as in the swcacti prototype, plus statsmodels/pyarrow/openpyxl),
# every wheel pinned by hash. Not on ENV PATH: it would shadow the system python3
# that the desktop uses. Interactive shells get it first on PATH. The import check
# runs with a throwaway HOME: as root it would leave ~/.config/matplotlib root-owned.
RUN --mount=type=bind,source=requirements.lock,target=/tmp/requirements.lock \
    python3 -m venv /opt/oubliette/venv && \
    /opt/oubliette/venv/bin/pip install --no-cache-dir --disable-pip-version-check --require-hashes --no-deps \
        -r /tmp/requirements.lock && \
    h=$(mktemp -d) && HOME="$h" /opt/oubliette/venv/bin/python -c "import pandas, numpy, scipy, matplotlib, seaborn, sklearn, statsmodels, pyarrow, openpyxl; print('analysis venv ok: pandas', pandas.__version__)" && \
    rm -rf "$h"

# snoopy: command logging through /etc/ld.so.preload. The preseed makes the
# package own the preload entry; without it the postinst removes the entry and
# nothing is ever logged. Until snoopy.ini is installed below its output is the
# (absent) syslog socket, so build steps log nowhere.
RUN echo 'snoopy snoopy/install-ld-preload boolean true' | debconf-set-selections && \
    apt-get update && apt-get install -y --no-install-recommends snoopy && \
    rm -rf /var/lib/apt/lists/* && \
    test "$(grep -c '/libsnoopy\.so$' /etc/ld.so.preload)" = 1

# Agent variant: the model. One RUN, so the 6.5 GB store is one layer; kept
# before the script and config layers, and before the ARG lines that change
# with every revision, so neither an edit nor a new tag pulls it again.
RUN --mount=type=bind,source=ollama/bake-model.sh,target=/tmp/bake-model.sh \
    if [ "${OUBLIETTE_VARIANT}" = agent ]; then \
        bash /tmp/bake-model.sh "${OLLAMA_MODEL}" "${OLLAMA_MODEL_DIGEST}"; \
    fi

# Agent variant: Claude Code, Codex, OpenCode and the filesystem MCP server move
# to a root-owned prefix (the base keeps them in the user-writable home), with
# root-owned managed settings that point them at the local model only. The
# hosted MCP servers and the MESA MCP server go (one of its tools calls out to
# the web). The three Ollama helper scripts are replaced by versions that
# download nothing and start the server with a fixed environment.
#
# OLLAMA_CONTEXT_LENGTH: the context window Ollama serves and the three agents
# are told about; measured to stay fully on a 16 GB GPU (ollama/README-ollama.md).
ARG OLLAMA_CONTEXT_LENGTH=65536
RUN --mount=type=bind,source=agents,target=/tmp/oubliette-agents \
    --mount=type=bind,source=ollama,target=/tmp/oubliette-ollama \
    if [ "${OUBLIETTE_VARIANT}" = agent ]; then \
        OUBLIETTE_MODEL="${OLLAMA_MODEL}" OUBLIETTE_CONTEXT_LENGTH="${OLLAMA_CONTEXT_LENGTH}" \
            bash /tmp/oubliette-agents/install-agents.sh && \
        install -m 755 /tmp/oubliette-ollama/mesa-ollama-start.sh /usr/local/bin/mesa-ollama-start && \
        install -m 755 /tmp/oubliette-ollama/mesa-gpu-check.sh /usr/local/bin/mesa-gpu-check && \
        install -m 755 /tmp/oubliette-ollama/motd-gpu.sh /etc/mesa/motd-gpu.sh; \
    fi

# ---- 2. session policy -------------------------------------------------------------

ARG OUBLIETTE_VERSION=1.0.0
ARG OUBLIETTE_TAG=dev
# seconds; the session resets when it is reached (the DE time limit does not
# hold: Extend adds 72 h per click)
ARG OUBLIETTE_MAX_SESSION=28800

LABEL org.label-schema.name="CyVerse VICE KASM Ubuntu Oubliette (${OUBLIETTE_VARIANT})" \
      org.label-schema.description="MESA KASM Ubuntu 24.04 desktop for protected data on CyVerse VICE: clipboard and transfers off, identity watermark, command and session audit log, no sudo; ${OUBLIETTE_VARIANT} variant" \
      org.label-schema.url="https://cyverse.org" \
      org.label-schema.vcs-url="https://github.com/idss-mesa/kasm" \
      org.label-schema.vendor="CyVerse" \
      org.label-schema.version="${OUBLIETTE_TAG}" \
      org.label-schema.schema-version="1.0.0" \
      org.cyverse.mesa.oubliette.base="${BASE_IMAGE}"

RUN if ! [[ "${OUBLIETTE_MAX_SESSION}" =~ ^[1-9][0-9]{1,8}$ ]]; then echo "OUBLIETTE_MAX_SESSION must be seconds" >&2; exit 1; fi

COPY --from=init-build /oubliette-init-${OUBLIETTE_VARIANT} /usr/local/sbin/oubliette-init
COPY --chmod=755 vnc_startup.sh /dockerstartup/vnc_startup.sh
COPY --chmod=644 kasmvnc.yaml /etc/kasmvnc/kasmvnc.yaml
COPY --chmod=644 snoopy.ini /etc/snoopy.ini
# The directory is made here, with its mode: a COPY --chmod into a directory that
# does not exist yet gives the directory that mode too in newer BuildKit (644: the
# session user could not enter it), and 755 in older ones.
RUN install -d -o root -g root -m 755 /etc/oubliette /opt/oubliette /opt/oubliette/bin
COPY --chmod=644 bash-audit.sh bashrc-audit.sh /etc/oubliette/
COPY --chmod=755 oubliette-audit.py /opt/oubliette/bin/oubliette-audit
COPY --chmod=755 oubliette-check.sh /opt/oubliette/bin/oubliette-check
COPY --chmod=755 consent/oubliette-notice.sh /opt/oubliette/bin/oubliette-notice
COPY --chmod=644 consent/oubliette-notice.desktop /etc/xdg/autostart/oubliette-notice.desktop
COPY --chmod=644 applications/*.desktop /usr/share/applications/
COPY --chmod=755 motd-oubliette.sh /etc/motd

# Wire it up. KasmVNC's web root loses the Downloads directory (a symlink to
# ~/Downloads that it serves on the session URL) and becomes root-owned, as do
# both of its config files: the base leaves them writable by the session user.
# The panel clock shows seconds: Xvnc sends the watermark only with a screen
# update, so a screen that changes every second is what gets a newly connected
# viewer watermarked within a second or two instead of up to a minute.
RUN chmod 755 /usr/local/sbin/oubliette-init && \
    for b in oubliette-audit oubliette-check oubliette-notice; do ln -sf "/opt/oubliette/bin/$b" "/usr/local/bin/$b"; done && \
    sed -i '1i # KASM Ubuntu Oubliette: bash started with a socket as stdin (how Node starts\n# a child) reads this file and not BASH_ENV; log its command here instead\ncase $- in *i*) ;; *) . /etc/oubliette/bash-audit.sh ;; esac\n' /etc/bash.bashrc && \
    printf '\n# KASM Ubuntu Oubliette: command logging for interactive shells\n. /etc/oubliette/bashrc-audit.sh\n' >> /etc/bash.bashrc && \
    test "$(grep -c 'oubliette/bash' /etc/bash.bashrc)" = 2 && \
    rm -rf /usr/share/kasmvnc/www/Downloads && \
    clock=0 && \
    for f in /etc/xdg/xfce4/panel/default.xml \
             /home/kasm-user/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml \
             /home/kasm-default-profile/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml; do \
        if [ -f "$f" ] && grep -q 'value="clock"/>' "$f"; then \
            sed -i 's|value="clock"/>|value="clock"><property name="digital-time-format" type="string" value="%T"/></property>|' "$f" && \
            chown --reference="$(dirname "$f")" "$f" && clock=$((clock + 1)); \
        fi; \
    done && \
    test "$clock" -ge 1 && \
    chown -R root:root /usr/share/kasmvnc/www /etc/kasmvnc /usr/share/kasmvnc/kasmvnc_defaults.yaml /etc/oubliette /opt/oubliette/bin && \
    chmod 644 /etc/kasmvnc/kasmvnc.yaml /usr/share/kasmvnc/kasmvnc_defaults.yaml && \
    printf 'OUB_VERSION=%q\nOUB_TAG=%q\nOUB_VARIANT=%q\nOUB_BASE=%q\nOUB_MAX_SESSION=%q\n' \
        "${OUBLIETTE_VERSION}" "${OUBLIETTE_TAG}" "${OUBLIETTE_VARIANT}" "${BASE_IMAGE}" "${OUBLIETTE_MAX_SESSION}" \
        > /etc/oubliette/release && \
    printf '%s\n' "${OUBLIETTE_VARIANT}" > /etc/oubliette/variant && \
    chmod 644 /etc/oubliette/release /etc/oubliette/variant

# ---- 3. removal, offline package fetchers, privilege lockdown ------------------------

# Browsers, mail, chat, sync and remote-desktop clients, transfer tools, screen
# capture, the Kasm helper services; the agent CLIs too in the user variant.
# Fails the build if anything on its list survives.
RUN --mount=type=bind,source=remove-apps.sh,target=/tmp/remove-apps.sh \
    --mount=type=bind,source=offline,target=/tmp/oubliette-offline \
    bash /tmp/remove-apps.sh "${OUBLIETTE_VARIANT}"

# No sudo, setuid/setgid bits, file capabilities or usable passwords: the script
# the AI Sandbox images use, unmodified (it is shared by the idss-mesa repos).
RUN --mount=type=bind,from=sandbox,source=mesa-sandbox-lockdown.sh,target=/tmp/mesa-sandbox-lockdown.sh \
    bash /tmp/mesa-sandbox-lockdown.sh kasm-user

# ---- 4. environment ------------------------------------------------------------------

# PATH names no directory in the user-writable home (the base puts three of them
# first). BASH_ENV is the bash layer of the command log. The Ollama settings matter on the agent image only:
# a read-only model store, no pruning of it, and no forwarding of ":cloud" models
# to ollama.com.
ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/go/bin \
    MESA_SANDBOX=1 \
    MESA_OUBLIETTE=1 \
    OUBLIETTE_VARIANT=${OUBLIETTE_VARIANT} \
    OUBLIETTE_VERSION=${OUBLIETTE_TAG} \
    OUBLIETTE_MODEL=${OLLAMA_MODEL} \
    OLLAMA_MODELS=/opt/ollama/models \
    OLLAMA_NOPRUNE=1 \
    OLLAMA_NO_CLOUD=1 \
    OLLAMA_CONTEXT_LENGTH=${OLLAMA_CONTEXT_LENGTH} \
    BASH_ENV=/etc/oubliette/bash-audit.sh

# /etc/oubliette/session-env is the whole environment of a session: oubliette-init
# drops everything passed in at launch except a short allow-list. Written from
# this image's own ENV so `docker exec` and the desktop agree.
RUN keep="HOME PATH LANG LANGUAGE LC_ALL SHELL TERM TZ DISPLAY DISTRO STARTUPDIR KASM_VNC_PATH LD_LIBRARY_PATH \
          GOMP_SPINCOUNT OMP_WAIT_POLICY START_XFCE4 MESA_SANDBOX MESA_OUBLIETTE OUBLIETTE_VARIANT OUBLIETTE_VERSION BASH_ENV" && \
    if [ "${OUBLIETTE_VARIANT}" = agent ]; then \
        keep="$keep OUBLIETTE_MODEL NVIDIA_DRIVER_CAPABILITIES VGL_DISPLAY MESA_TORCH_PYTHON MESA_CUDA_COMPAT_DIR CUDA_CACHE_MAXSIZE \
              OLLAMA_HOST OLLAMA_MODELS OLLAMA_NOPRUNE OLLAMA_NO_CLOUD OLLAMA_CONTEXT_LENGTH OLLAMA_FLASH_ATTENTION \
              OLLAMA_KV_CACHE_TYPE OLLAMA_KEEP_ALIVE OLLAMA_NUM_PARALLEL OLLAMA_MAX_LOADED_MODELS"; \
    fi && \
    for v in $keep; do [ -n "${!v:-}" ] && printf '%s=%s\n' "$v" "${!v}"; done > /etc/oubliette/session-env && \
    chmod 644 /etc/oubliette/session-env && grep -q '^HOME=/home/kasm-user$' /etc/oubliette/session-env

# ---- 5. checks as the session user ---------------------------------------------------

USER 1000
# Everything a session reads as uid 1000 must be readable by uid 1000: root, who
# builds the image, can enter a directory of any mode, so only this user can tell.
RUN for f in /etc/oubliette/session-env /etc/oubliette/bash-audit.sh /etc/oubliette/bashrc-audit.sh \
             /etc/oubliette/release /etc/oubliette/variant /etc/kasmvnc/kasmvnc.yaml /etc/snoopy.ini \
             /opt/oubliette/bin/oubliette-audit /opt/oubliette/bin/oubliette-check \
             /opt/oubliette/bin/oubliette-notice /dockerstartup/vnc_startup.sh /etc/motd; do \
        [ -r "$f" ] || { echo "uid $(id -u) cannot read $f: $(ls -ld "$(dirname "$f")" 2>&1)" >&2; exit 1; }; \
    done && \
    for d in /etc/oubliette /opt/oubliette /opt/oubliette/bin; do \
        [ "$(stat -c '%U %a' "$d")" = "root 755" ] || { echo "$d is $(stat -c '%U %a' "$d"), expected root 755" >&2; exit 1; }; \
    done && echo "policy files readable by uid $(id -u)"
# The policy must parse in this KasmVNC (an unknown key stops the desktop), and
# the flags the session depends on must reach Xvnc. vncserver writes into HOME
# even on a dry run, so it gets a throwaway one.
RUN h=$(mktemp -d) && \
    out=$(HOME="$h" IPLANT_USER=build-check IPLANT_EXECUTION_ID=build-check \
        vncserver -dry-run \
            -config /usr/share/kasmvnc/kasmvnc_defaults.yaml,/etc/kasmvnc/kasmvnc.yaml \
            -disableBasicAuth -SendCutText 0 -AcceptCutText 0 -SendPrimary 0 \
            -AllowOverride AcceptPointerEvents -DLP_Log info 2>&1) || { echo "$out"; exit 1; } && \
    flat=$(printf '%s' "$out" | tr -d "'") && \
    for want in "-SendCutText 0" "-AcceptCutText 0" "-SendPrimary 0" "-AllowOverride AcceptPointerEvents" \
                "-DLP_Log info" "-DLP_WatermarkText build-check build-check" "-IdleTimeout 900" \
                "-PublicIP 127.0.0.1" "-IgnoreClientSettingsKasm 1"; do \
        case "$flat" in *"$want"*) ;; *) echo "vncserver -dry-run: missing '$want' in:"; echo "$out"; exit 1 ;; esac; \
    done && \
    case "$flat" in *UnixRelay*|*"-SendCutText 1"*|*"-AcceptCutText 1"*) echo "$out"; exit 1 ;; esac && \
    rm -rf "$h" && echo "kasmvnc policy ok"

# ---- 6. audit spool, ownership ---------------------------------------------------------

USER root
# The spool is created last and empty: the session user owns it (every writer is
# uid 1000), and nothing from the build may be in it. The GPU base ships a
# root-owned ~/.conda and ~/.cache/conda; those few files are handed to the user
# (only the strays are touched, so nothing else is copied into the layer), and
# then nothing in the home may belong to anyone else.
RUN rm -rf /var/log/oubliette && install -d -o 1000 -g 1000 -m 0700 /var/log/oubliette && \
    for d in /home/kasm-user/.conda /home/kasm-user/.cache/conda; do \
        if [ -e "$d" ]; then find "$d" -xdev ! -uid 1000 -exec chown -h 1000:1000 {} +; fi; \
    done && \
    stray=$(find /home/kasm-user -xdev ! -uid 1000 -print -quit) && \
    if [ -n "$stray" ]; then echo "root-owned file left in the home: $stray" >&2; exit 1; fi && \
    test ! -e /usr/share/kasmvnc/www/Downloads && \
    test "$(stat -c '%U:%a' /etc/kasmvnc/kasmvnc.yaml)" = root:644

USER kasm-user
WORKDIR /home/kasm-user/data-store

# Static launcher: replaces the launch environment, then runs the startup chain
# (see oubliette-init.c). Arguments are ignored.
ENTRYPOINT ["/usr/local/sbin/oubliette-init"]
