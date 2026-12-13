#!/bin/bash
# oubliette-check — print the policy this session is actually running under.
# Reads live state (Xvnc's real arguments, running processes), not the config
# files, so it shows what is in force. Menu entry: Applications > System >
# Oubliette Check. Exit status: number of checks that failed.
. /etc/oubliette/release

G=$'\e[38;2;74;222;128m'; O=$'\e[38;2;212;113;42m'; M=$'\e[38;2;74;98;114m'; C=$'\e[38;2;45;212;191m'; R=$'\e[0m'
bad=0
ok()   { printf '  %sok%s    %s\n' "$G" "$R" "$1"; }
fail() { printf '  %sFAIL%s  %s\n' "$O" "$R" "$1"; bad=$((bad + 1)); }
info() { printf '  %s%-18s%s %s\n' "$C" "$1" "$R" "$2"; }

printf '\n%sKASM Ubuntu Oubliette%s  %s (%s)\n\n' "$C" "$R" "$OUB_TAG" "$OUB_VARIANT"
info "CyVerse user" "${IPLANT_USER:-unknown}"
info "Execution id" "${IPLANT_EXECUTION_ID:-unknown}"
info "Session limit" "$((OUB_MAX_SESSION / 3600)) h $(((OUB_MAX_SESSION % 3600) / 60)) min, then the session resets"
info "Idle viewer" "disconnected after 15 min without input; work keeps running"
echo

# Xvnc's argv, as the kernel has it
xvnc_args=
for p in /proc/[0-9]*; do
    read -r comm < "$p/comm" 2>/dev/null || continue
    if [ "$comm" = Xvnc ]; then
        xvnc_args=$(tr '\0' '\n' < "$p/cmdline")
        break
    fi
done
arg_is() {  # flag value: true when "<flag>\n<value>" is in the argv
    [[ $'\n'"$xvnc_args"$'\n' == *$'\n'"$1"$'\n'"$2"$'\n'* ]]
}
if [ -z "$xvnc_args" ]; then
    fail "Xvnc is not running"
else
    arg_is -SendCutText 0   && ok "clipboard out of the session: off" || fail "clipboard out of the session is not off"
    arg_is -AcceptCutText 0 && ok "clipboard into the session: off"   || fail "clipboard into the session is not off"
    arg_is -SendPrimary 0   && ok "primary selection: off"            || fail "primary selection is not off"
    arg_is -AllowOverride AcceptPointerEvents && ok "runtime overrides: pointer only" || fail "runtime override list is wider than the pointer"
    arg_is -DLP_Log info    && ok "KasmVNC DLP log: info"             || fail "KasmVNC DLP log is not at info"
    if [[ $xvnc_args == *-DLP_WatermarkText*"${IPLANT_USER:-@@none@@}"* ]]; then
        ok "watermark carries your username"
    else
        fail "watermark does not carry your username"
    fi
    [[ $xvnc_args == *-UnixRelay* ]] && fail "a print relay is configured" || ok "no print or file relay"
fi

fwd=0
for p in /proc/[0-9]*; do
    [[ $(tr '\0' ' ' < "$p/cmdline" 2>/dev/null) == *oubliette-audit* ]] && fwd=1 && break
done
[ "$fwd" = 1 ] && ok "audit forwarder running (commands and tool calls are recorded)" || fail "audit forwarder is not running"
[ -e /etc/mesa/sandbox ] && ! command -v sudo >/dev/null 2>&1 && ok "no sudo, setuid or file capabilities" || fail "sandbox lockdown marker missing or sudo present"
[ ! -e /usr/share/kasmvnc/www/Downloads ] && ok "no download directory on the session URL" || fail "download directory is served on the session URL"

if [ "$OUB_VARIANT" = agent ]; then
    echo
    info "Local model" "${OUBLIETTE_MODEL:-unknown} (Ollama on 127.0.0.1:11434; nothing else is configured)"
    if command -v ollama >/dev/null 2>&1 && models=$(ollama list 2>/dev/null); then
        [[ $models == *"${OUBLIETTE_MODEL:-@@none@@}"* ]] && ok "the baked model is being served" || fail "the baked model is not listed by Ollama"
    else
        fail "Ollama is not answering on loopback"
    fi
    [ "${OLLAMA_NO_CLOUD:-}" = 1 ] && ok "Ollama cloud models disabled" || fail "OLLAMA_NO_CLOUD is not set in this shell"
    # managed settings plus whatever is in the home now: loopback endpoints only,
    # no remote MCP server, audit hooks in place
    if out=$(check-agent-configs --model "${OUBLIETTE_MODEL:-}" 2>&1); then
        ok "agent settings: local model only, audit hooks on"
    else
        fail "agent settings check failed:"
        printf '%s\n' "$out" | sed 's/^/          /'
    fi
fi

printf '\n  %sThis image cannot block network egress or stop Data Store transfers;\n  see the README section "What this image cannot do".%s\n\n' "$M" "$R"
exit "$bad"
