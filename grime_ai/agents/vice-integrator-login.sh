#!/bin/bash
# Store CyVerse credentials for the vice-app-integrator MCP server.
# VICE pods have no OS keychain, so `vice-app-integrator auth login` cannot
# save them; this writes ~/.config/vice-app-integrator/env (chmod 600) instead,
# after checking them against Terrain. The home directory is discarded when the
# analysis ends, so run this once per session.
set -euo pipefail
dir="$HOME/.config/vice-app-integrator"
base="${VICE_INTEGRATOR_BASE_URL:-https://de.cyverse.org/terrain}"
read -rp "CyVerse username [${IPLANT_USER:-}]: " user
user=${user:-${IPLANT_USER:-}}
[ -n "$user" ] || { echo "no username" >&2; exit 1; }
read -rsp "CyVerse password: " pw; echo
# credentials go to curl on stdin (-K -), not argv; escape \ and " for its config syntax
cred="$user:$pw"; cred=${cred//\\/\\\\}; cred=${cred//\"/\\\"}
code=$(printf 'user = "%s"\n' "$cred" | curl -s -o /dev/null -w '%{http_code}' -K - "$base/token/keycloak")
[ "$code" = 200 ] || { echo "Terrain login failed (HTTP $code); nothing saved." >&2; exit 1; }
umask 077
mkdir -p "$dir"
q() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
{
    echo "VICE_INTEGRATOR_BASE_URL=$(q "$base")"
    echo "VICE_INTEGRATOR_USERNAME=$(q "$user")"
    echo "VICE_INTEGRATOR_PASSWORD=$(q "$pw")"
} > "$dir/env"
chmod 600 "$dir/env"
echo "Saved to $dir/env (mode 600). Restart Claude Code / Codex / OpenCode / agy to load the vice-app-integrator MCP server."
