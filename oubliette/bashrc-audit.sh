# /etc/oubliette/bashrc-audit.sh — sourced from /etc/bash.bashrc, which bash
# reads before the user-owned ~/.bashrc in every interactive shell.
#
# Records each line entered at a prompt (through the audit spool) and puts the
# analysis Python environment first on PATH for people at a terminal.
case $- in
*i*)
    HISTCONTROL=
    HISTIGNORE=
    __oub_prompt() {
        local __oub_status=$? __oub_line
        __oub_line=$(HISTTIMEFORMAT='' builtin history 1 2>/dev/null) || __oub_line=
        if [[ -n $__oub_line && $__oub_line != "${__oub_last-}" ]]; then
            __oub_last=$__oub_line
            # drop the history number: "  123  command"
            __oub_line=${__oub_line#"${__oub_line%%[![:space:]]*}"}
            __oub_line=${__oub_line#*[[:space:]]}
            __oub_line=${__oub_line#"${__oub_line%%[![:space:]]*}"}
            __oub_line=${__oub_line:0:1500}
            __oub_line=${__oub_line//\\/\\\\}
            { printf 'OUB2 %s kind=i pid=%s ppid=%s cmd=%s\n' "$EPOCHREALTIME" "$$" "$PPID" \
                "${__oub_line//$'\n'/\\n}" >> /var/log/oubliette/bash.log; } 2>/dev/null
        fi
        return "$__oub_status"
    }
    PROMPT_COMMAND=__oub_prompt
    readonly -f __oub_prompt
    readonly PROMPT_COMMAND HISTCONTROL HISTIGNORE
    [ -d /opt/oubliette/venv/bin ] && PATH=/opt/oubliette/venv/bin:$PATH
    ;;
esac
