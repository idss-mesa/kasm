#!/bin/bash
# GRIME-AI launcher (installed as /usr/local/bin/grime-ai and grime-ai-sage).
# Runs GRIME-AI / SAGE from the /opt/grimeai conda env without putting that env
# on the desktop's PATH (its python would shadow the system python3 that
# vnc_startup.sh needs).
set -u

# :gpu base: CUDA forward-compat env (no-op on CPU images and R580+ hosts)
if [ -r /etc/profile.d/mesa-gpu-env.sh ]; then . /etc/profile.d/mesa-gpu-env.sh; fi

GRIME_PREFIX=/opt/grimeai
export PATH="$GRIME_PREFIX/bin:$PATH"
# The Kasm base puts /usr/lib/x86_64-linux-gnu first on LD_LIBRARY_PATH, which
# makes the env's Qt5 load the system Qt/ICU libraries; the env's lib goes first.
export LD_LIBRARY_PATH="$GRIME_PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
# Qt in a container without /dev/dri: software Qt Quick, no XCB GL integration
# (as upstream's Docker image), QtWebEngine (maps, NEON pages) without its
# Chromium sandbox, which needs user namespaces the pod does not have.
export QT_XCB_GL_INTEGRATION="${QT_XCB_GL_INTEGRATION:-none}"
export QT_QUICK_BACKEND="${QT_QUICK_BACKEND:-software}"
export QTWEBENGINE_DISABLE_SANDBOX=1
export QTWEBENGINE_CHROMIUM_FLAGS="${QTWEBENGINE_CHROMIUM_FLAGS:---no-sandbox}"
# GRIME-AI keeps settings and outputs under ~/Documents/GRIME-AI
mkdir -p "$HOME/Documents"

case "$(basename "$0")" in
    grime-ai-sage) exec "$GRIME_PREFIX/bin/sage" "$@" ;;
    *)             exec "$GRIME_PREFIX/bin/grime-ai" "$@" ;;
esac
