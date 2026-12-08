#!/bin/bash
# MCP stdio launcher for vice-app-integrator (registered with every agent CLI).
# Credentials come from ~/.config/vice-app-integrator/env (written by
# `vice-integrator-login`, chmod 600), never from the agent configs or argv.
# Without them the server cannot start: say so on stderr, which agents show.
set -u
env_file="$HOME/.config/vice-app-integrator/env"
if [ -r "$env_file" ]; then set -a; . "$env_file"; set +a; fi
if [ -z "${VICE_INTEGRATOR_TOKEN:-}" ] && { [ -z "${VICE_INTEGRATOR_USERNAME:-}" ] || [ -z "${VICE_INTEGRATOR_PASSWORD:-}" ]; }; then
    echo "vice-app-integrator: no CyVerse credentials. Run 'vice-integrator-login' in a terminal, then restart the agent." >&2
    exit 1
fi
exec /usr/local/bin/vice-app-integrator --fs-root "$HOME" "$@"
