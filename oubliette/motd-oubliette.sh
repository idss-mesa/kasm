#!/bin/bash
# /etc/motd — KASM Ubuntu Oubliette terminal notice. Replaces the MESA landing
# screen outright (it advertises agents, AI Verde and transfers that are not
# here). Run from ~/.bashrc in interactive shells. Palette as latest/01-custom.
. /etc/oubliette/release 2>/dev/null
M=$'\e[38;2;74;98;114m'; C=$'\e[38;2;45;212;191m'; T=$'\e[38;2;205;217;229m'
O=$'\e[38;2;212;113;42m'; G=$'\e[38;2;74;222;128m'; R=$'\e[0m'
kv() { printf '  %s%-9s%s%s%s\n' "$C" "$1" "$T" "$2" "$R"; }

echo
printf '  %sKASM Ubuntu Oubliette%s  %s%s%s\n' "$O" "$R" "$M" "${OUB_TAG:-} · monitored session for protected data" "$R"
printf '  %s%s%s\n' "$M" '──────────────────────────────────────────────────────────────' "$R"
kv USER    "${IPLANT_USER:-unknown} (execution ${IPLANT_EXECUTION_ID:-unknown})"
kv SCREEN  "watermarked with your username and the time"
kv LOGGED  "commands you run$([ "${OUB_VARIANT:-}" = agent ] && printf ', agent tool calls'), viewer connections"
kv OFF     "clipboard, file transfer, printing, audio, browsers, sudo"
kv SESSION "resets after $(( ${OUB_MAX_SESSION:-28800} / 3600 )) h; the viewer disconnects after 15 idle min"
if [ "${OUB_VARIANT:-}" = agent ]; then
    kv AGENTS "claude · codex · opencode, on the local model only (no web tools)"
    # GPU, driver, baked model and Ollama state
    [ -x /etc/mesa/motd-gpu.sh ] && /etc/mesa/motd-gpu.sh
fi
echo
if [ -s "$HOME/.irods/.irodsA" ]; then
    printf '  %sCyVerse Data Store: signed in%s\n' "$C" "$R"
else
    printf '  %sSign in to the CyVerse Data Store:%s %scyverse-login%s\n' "$C" "$R" "$G" "$R"
fi
printf '  %sData Store: /data-store · gocmd help · policy in force: oubliette-check%s\n' "$M" "$R"
printf '  %sPython with pandas, scipy, scikit-learn, statsmodels: python%s\n\n' "$M" "$R"
