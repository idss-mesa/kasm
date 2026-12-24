# MESA KASM Ubuntu desktop — built from cyverse-vice/kasm-ubuntu `24.04`
# (the variant upstream publishes as vice/kasm/ubuntu:latest)
FROM kasmweb/ubuntu-noble-desktop:1.17.0-rolling-daily

LABEL org.label-schema.name="CyVerse VICE MESA KASM Ubuntu" \
      org.label-schema.description="KASM Ubuntu 24.04 GNOME desktop with agentic AI CLIs and MESA MCP servers for CyVerse VICE" \
      org.label-schema.url="https://cyverse.org" \
      org.label-schema.vcs-url="https://github.com/idss-mesa/kasm" \
      org.label-schema.vendor="CyVerse" \
      org.label-schema.schema-version="1.0.0"

USER root

ARG TARGETARCH=amd64
# ---------------------------------------------------------------------------
# Pinned, checksum-verified downloads (2026-10 security review). Bump the
# version AND its hash together: a mismatch fails the build.
# ---------------------------------------------------------------------------
ARG GO_VERSION="1.27.3"
ARG GO_SHA256_AMD64=65efbc80fdc1fa2cd2631cad5b481777a68e8725f34e89f50fc6ac714e379b40
ARG GCM_VERSION="2.7.3"
ARG GCM_SHA256_X64=a5431e1b6f25aa8b424e747d880f86e74c739ad52e72c924a7b1a25d87ac7e72
ARG NODE_VERSION=22.23.4
ARG GOCMD_VERSION=v0.12.5
ARG GOCMD_SHA256_AMD64=af551f8cb2f3f5df63fb3a8eb1bf605c7f27e50ec10283a5375190239db9f57a
ARG AWSCLI_VERSION=2.38.5
ARG AWSCLI_SHA256_X86_64=5def7d1b7e55d892f9a381bb2cb2081a685712464be0d36d5d706af0ac48d0d3
ARG DUCKDB_SHA256_AMD64=c6507206baf7793c6013dbd82368469a45f20dc0e17a6f92f204602f652ed2bc
ARG CLAUDE_CODE_VERSION=2.1.310
ARG CODEX_VERSION=0.164.0
ARG CCR_VERSION=3.1.3
ARG MCP_FS_VERSION=2.0.1
ARG OPENCODE_VERSION=1.19.4
# jetstream-mcp release binary (x86_64 only upstream; see the install step)
ARG JETSTREAM_MCP_VERSION=v0.6.0
ARG JETSTREAM_MCP_SHA256_AMD64=a468e9138d0caec27d40d07d7c3022dde85b0adc05493f95c720e786aa7c6eae

# System dependencies: upstream set plus the MESA stack. `apt-get upgrade` first:
# the Kasm rolling base lags Ubuntu security updates (openssl, linux-libc-dev, ...)
RUN apt-get update && \
    apt-get upgrade -y --no-install-recommends && \
    apt-get install -y --no-install-recommends \
        lsb-release apt-transport-https ca-certificates curl wget gnupg \
        libfreetype6-dev pkg-config libx11-dev gcc gettext less \
        software-properties-common apt-utils glances htop nano sudo git tmux \
        unzip xz-utils socat bubblewrap python3 python3-venv python3-pip \
        figlet lolcat s3fs fuse && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# GNOME session bits (upstream)
RUN apt-get update && \
    apt-get install -y --no-install-recommends gnome-session gnome-shell \
        gnome-control-center gnome-terminal gnome-system-monitor gnome-tweaks && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# kasm-user: passwordless sudo, bash as login shell (the base sets /bin/sh,
# which means desktop terminals never read ~/.bashrc)
RUN usermod -aG sudo -s /bin/bash kasm-user && \
    echo "kasm-user ALL=NOPASSWD: ALL" >> /etc/sudoers && \
    mkdir -p /home/kasm-user/.irods /home/kasm-user/data-store /home/kasm-user/Desktop && \
    chown -R 1000:1000 /home/kasm-user

# Node.js 22 from the official tarball, verified against nodejs.org's SHASUMS256.txt
# (replaces the unpinned `curl deb.nodesource.com/setup_22.x | bash`)
RUN curl -fsSL -o /tmp/node.tar.xz "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" && \
    curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/SHASUMS256.txt" | grep " node-v${NODE_VERSION}-linux-x64.tar.xz$" | sed 's|  .*|  /tmp/node.tar.xz|' | sha256sum -c - && \
    tar -xJ -C /usr/local --strip-components=1 --exclude='*/CHANGELOG.md' --exclude='*/LICENSE' --exclude='*/README.md' -f /tmp/node.tar.xz && \
    rm -f /tmp/node.tar.xz && node --version && npm --version

# GitHub CLI
RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg && \
    chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | tee /etc/apt/sources.list.d/github-cli.list > /dev/null && \
    apt-get update && apt-get install -y gh && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# Git Credential Manager (pinned + sha256)
RUN wget -q https://github.com/git-ecosystem/git-credential-manager/releases/download/v${GCM_VERSION}/gcm-linux-x64-${GCM_VERSION}.deb -O /tmp/gcm.deb && \
    echo "${GCM_SHA256_X64}  /tmp/gcm.deb" | sha256sum -c - && \
    dpkg -i /tmp/gcm.deb && rm -f /tmp/gcm.deb
ENV GCM_CREDENTIAL_STORE=cache

# Go, then the iRODS MCP server (https://github.com/idss-mesa/irods-mcp-server)
RUN curl -fsSL -o /tmp/go.tgz "https://go.dev/dl/go${GO_VERSION}.linux-${TARGETARCH}.tar.gz" && \
    echo "${GO_SHA256_AMD64}  /tmp/go.tgz" | sha256sum -c - && \
    tar -xz -C /usr/local -f /tmp/go.tgz && rm -f /tmp/go.tgz && \
    git clone --depth 1 https://github.com/idss-mesa/irods-mcp-server /tmp/irods-mcp-server && \
    cd /tmp/irods-mcp-server && \
    CGO_ENABLED=0 GOPATH=/tmp/go GOCACHE=/tmp/go-cache /usr/local/go/bin/go build -o /usr/local/bin/irods-mcp-server ./cmd/main.go && \
    cd / && rm -rf /tmp/irods-mcp-server /tmp/go /tmp/go-cache

# jetstream-mcp: Jetstream2 docs + OpenStack MCP server (pinned + sha256)
# https://gitlab.com/jetstream-cloud/jetstream2/jetstream-mcp
# Upstream publishes an x86_64 binary only. On other arches the launcher shim
# /usr/local/bin/jetstream-mcp (configs/jetstream-mcp-shim.sh) says so, and the
# hosted jetstream-auth server in the agent configs still works.
RUN if [ "$TARGETARCH" = "amd64" ]; then \
      curl -fsSL -o /tmp/jetstream-mcp "https://gitlab.com/api/v4/projects/84940590/packages/generic/jetstream-mcp/${JETSTREAM_MCP_VERSION}/jetstream-mcp-x86_64-linux-gnu" && \
      echo "${JETSTREAM_MCP_SHA256_AMD64}  /tmp/jetstream-mcp" | sha256sum -c - && \
      install -D -m 755 /tmp/jetstream-mcp /usr/local/libexec/jetstream-mcp && rm -f /tmp/jetstream-mcp; \
    else echo "jetstream-mcp: no ${TARGETARCH} build upstream, skipped"; fi

# GoCommands (pinned + sha256; not self-upgraded from ~/.bashrc any more)
# https://learning.cyverse.org/ds/gocommands/
RUN curl -fsSL -o /tmp/gocmd.tgz "https://github.com/cyverse/gocommands/releases/download/${GOCMD_VERSION}/gocmd-${GOCMD_VERSION}-linux-${TARGETARCH}.tar.gz" && \
    echo "${GOCMD_SHA256_AMD64}  /tmp/gocmd.tgz" | sha256sum -c - && \
    tar -xz -C /usr/local/bin -f /tmp/gocmd.tgz && rm -f /tmp/gocmd.tgz && gocmd --version

# AWS CLI (pinned + sha256)
RUN curl -fsSL -o /tmp/awscliv2.zip "https://awscli.amazonaws.com/awscli-exe-linux-x86_64-${AWSCLI_VERSION}.zip" && \
    echo "${AWSCLI_SHA256_X86_64}  /tmp/awscliv2.zip" | sha256sum -c - && \
    unzip -q /tmp/awscliv2.zip -d /tmp && \
    /tmp/aws/install --bin-dir /usr/local/bin --install-dir /usr/local/aws-cli --update && \
    rm -rf /tmp/awscliv2.zip /tmp/aws

# mesa-mcp and mesa-ducklake in a dedicated venv (cyverse-login uses
# /opt/mesa/bin/python3 for iRODS password obfuscation)
# Pinned to release tags: DuckDB 2.0 (mesa-ducklake >= 0.2) writes catalogs
# DuckDB 1.x cannot open, and a changed ref also invalidates this layer's cache.
# The [ducklake] extra enforces mesa-mcp's mesa-ducklake>=0.2 floor; the
# assertion fails the build if the venv Python or DuckDB is too old.
ARG MESA_DUCKLAKE_REF=v0.2.0
ARG MESA_MCP_REF=v0.2.0
RUN /usr/bin/python3 -m venv /opt/mesa && \
    /opt/mesa/bin/pip install --no-cache-dir \
      "mesa-ducklake @ git+https://github.com/idss-mesa/mesa-ducklake@${MESA_DUCKLAKE_REF}" \
      "mesa-mcp[ducklake] @ git+https://github.com/idss-mesa/mesa-mcp@${MESA_MCP_REF}" && \
    /opt/mesa/bin/python -c "import sys, duckdb; from importlib.metadata import version as v; assert sys.version_info >= (3, 11), sys.version; assert duckdb.__version__.startswith('2.'), duckdb.__version__; print('mesa-mcp', v('mesa-mcp'), 'mesa-ducklake', v('mesa-ducklake'), 'duckdb', duckdb.__version__)" && \
    ln -s /opt/mesa/bin/mesa-ducklake /usr/local/bin/

# DuckDB 2.0 for users: the `duckdb` CLI on PATH.
# Same major as /opt/mesa, so catalogs mesa-ducklake writes (DuckDB 2-only)
# open here too.
ARG DUCKDB_VERSION=2.0.0
RUN DUCKDB_ARCH=$([ "$TARGETARCH" = "arm64" ] && echo arm64 || echo amd64) && \
    curl -fsSL -o /tmp/duckdb.tgz "https://github.com/duckdb/duckdb/releases/download/v${DUCKDB_VERSION}/duckdb-cli-linux-${DUCKDB_ARCH}.tar.gz" && \
    echo "${DUCKDB_SHA256_AMD64}  /tmp/duckdb.tgz" | sha256sum -c - && \
    tar -xz -C /usr/local/bin -f /tmp/duckdb.tgz duckdb && rm -f /tmp/duckdb.tgz && \
    duckdb --version | grep "^v${DUCKDB_VERSION} "

# FUSE for non-root users and the /osn mount root
RUN echo "user_allow_other" >> /etc/fuse.conf && \
    chmod 644 /etc/fuse.conf && \
    mkdir -p /osn && chmod 755 /osn && chown 1000:1000 /osn

USER kasm-user

# Agent CLIs: Claude Code, OpenAI Codex, Claude Code Router (AI Verde bridge)
# Versions pinned (ARGs above); the agent configs run mcp-server-filesystem directly
# instead of `npx -y` fetching the newest release at every agent start
RUN npm config set prefix /home/kasm-user/.npm-global && \
    npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" "@openai/codex@${CODEX_VERSION}" \
        "@musistudio/claude-code-router@${CCR_VERSION}" "@modelcontextprotocol/server-filesystem@${MCP_FS_VERSION}" && \
    npm cache clean --force && \
    test -x /home/kasm-user/.npm-global/bin/mcp-server-filesystem

# Antigravity CLI (agy) and OpenCode
RUN mkdir -p /home/kasm-user/.cache/antigravity/staging && \
    curl -fsSL https://antigravity.google/cli/install.sh | bash
# (no `opencode --version` here: it creates ~/.config/opencode, which is root-owned
#  until the chown at the end of this file; the installer itself verifies the version)
RUN curl -fsSL https://opencode.ai/install | bash -s -- --no-modify-path --version "${OPENCODE_VERSION}" && \
    test -x /home/kasm-user/.opencode/bin/opencode

# Shell: MESA prompt + landing screen
RUN echo ". /etc/profile.d/mesa-prompt.sh" >> /home/kasm-user/.bashrc && \
    echo 'if [[ $- == *i* ]] && [ -r /etc/motd ]; then /etc/motd; fi' >> /home/kasm-user/.bashrc && \
    printf 'set-option -g status off\nset -g mouse on\n' >> /home/kasm-user/.tmux.conf

ENV PATH="/home/kasm-user/.local/bin:/home/kasm-user/.npm-global/bin:/home/kasm-user/.opencode/bin:/usr/local/go/bin:/usr/games:${PATH}"

# ~/data-store is the CSI driver fuse mount point
WORKDIR /home/kasm-user/data-store

# ---------------------------------------------------------------------------
# Config / assets last so edits rebuild in seconds
# ---------------------------------------------------------------------------
USER root
COPY kasmvnc_defaults.yaml /usr/share/kasmvnc/kasmvnc_defaults.yaml
COPY --chmod=755 vnc_startup.sh /dockerstartup/vnc_startup.sh
COPY --chmod=755 mesa-metrics.sh /usr/local/bin/mesa-metrics.sh

COPY --chmod=755 01-custom /etc/motd
COPY mesa-prompt.sh /etc/profile.d/mesa-prompt.sh
COPY --chmod=755 mesa-init.sh /usr/local/bin/mesa-init.sh
COPY --chmod=755 osn-mount.sh /usr/local/bin/osn-mount.sh
COPY --chmod=755 configs/aiverde-setup.sh /usr/local/bin/aiverde-setup
COPY --chmod=755 configs/cyverse-login.sh /usr/local/bin/cyverse-login
COPY --chmod=755 configs/mesa-mcp-shim.sh /usr/local/bin/mesa-mcp
COPY --chmod=755 configs/jetstream-mcp-shim.sh /usr/local/bin/jetstream-mcp

COPY --chown=1000:1000 configs/claude.json /home/kasm-user/.claude.json
COPY --chown=1000:1000 configs/codex-config.toml /home/kasm-user/.codex/config.toml
COPY --chown=1000:1000 configs/opencode.json /home/kasm-user/.config/opencode/opencode.json
COPY --chown=1000:1000 configs/antigravity-mcp_config.json /home/kasm-user/.gemini/config/mcp_config.json
RUN chown -R 1000:1000 /home/kasm-user

USER kasm-user

ENTRYPOINT [ "/dockerstartup/vnc_startup.sh" ]
