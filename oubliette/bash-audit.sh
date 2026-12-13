# /etc/oubliette/bash-audit.sh — Oubliette command logging, bash layer.
#
# Named by BASH_ENV, so every non-interactive bash reads it before its first
# command: `bash -c '...'` (how the AI agents and most tools run commands) and
# bash scripts. It records the command string, which snoopy cannot see when the
# shell was started by Node, Go or Rust, or when the command is only builtins.
# Interactive shells are covered by /etc/oubliette/bashrc-audit.sh.
#
# It runs inside other people's scripts, so it must leave no trace there: no
# output, no failure (also under `set -eu`), no variables left behind, no
# background job.
{
    if [[ $$ != 1 && $EUID != 0 && -w /var/log/oubliette/bash.log ]]; then
        # the shell's own argv: $0 and "$@" are not set yet while BASH_ENV is read
        mapfile -d '' -t __oub_argv < "/proc/$$/cmdline"
        __oub_argv="${__oub_argv[*]}"
        __oub_argv=${__oub_argv:0:1500}
        __oub_argv=${__oub_argv//\\/\\\\}
        printf 'OUB2 %s kind=c pid=%s ppid=%s cmd=%s\n' "${EPOCHREALTIME-0}" "$$" "$PPID" \
            "${__oub_argv//$'\n'/\\n}" >> /var/log/oubliette/bash.log
        unset __oub_argv
    fi
} 2>/dev/null || :
:
