#!/bin/bash
# Oubliette (agent variant): lock the AI coding agents down to the local model.
#
# Run once, as root, at image build time, from the directory the Dockerfile
# copied oubliette/agents/ to:
#
#     COPY agents/ /tmp/oubliette-agents/
#     RUN OUBLIETTE_MODEL="${OUBLIETTE_MODEL}" bash /tmp/oubliette-agents/install-agents.sh
#
# What it does:
#   1. Moves Claude Code, Codex, OpenCode and the filesystem MCP server out of
#      the user's home into the root-owned prefix /opt/oubliette/agents, with
#      root-owned launchers in /usr/local/bin. The session user must not be
#      able to replace a program the audit trail depends on.
#   2. Deletes every agent the image does not offer (Antigravity, the Claude
#      Code router, the iRODS and MESA MCP servers) and every agent config the
#      base image left in the home (they point at hosted models and MCP
#      servers).
#   3. Installs the managed configuration of each agent, root:root 0644, with
#      the baked model name written in, plus the audit hook and its OpenCode
#      counterpart.
#   4. Proves the result: pinned versions, binaries run as uid 1000, the
#      filesystem MCP server answers, check-agent-configs passes.
#
# The base image's agent installs are moved, not reinstalled: the build is then
# reproducible and needs no npm registry. The versions are pinned below and a
# base image that carries anything else fails the build.
#
# Environment:
#   OUBLIETTE_MODEL           model baked into the image (default qwen3.5:9b)
#   OUBLIETTE_CONTEXT_LENGTH  context window served by Ollama (default 32768)
#
# Idempotent: a second run finds the agents already in the prefix and only
# rewrites the managed files.
set -euo pipefail

CLAUDE_CODE_VERSION="2.1.310"
CODEX_VERSION="0.164.0"
OPENCODE_VERSION="1.19.4"
MCP_FILESYSTEM_VERSION="2.0.1"

MODEL="${OUBLIETTE_MODEL:-qwen3.5:9b}"
CONTEXT="${OUBLIETTE_CONTEXT_LENGTH:-32768}"

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USER_NAME="kasm-user"
USER_ID=1000
USER_HOME="/home/kasm-user"
WORKSPACE="${USER_HOME}/workspace"
PREFIX="/opt/oubliette/agents"
MODULES="${PREFIX}/lib/node_modules"
NODE="/usr/local/bin/node"
PYTHON="/usr/bin/python3"

say() { echo "install-agents: $*"; }
die() { echo "install-agents: ERROR: $*" >&2; exit 1; }

[ "$(id -u)" = "0" ] || die "must run as root (image build step)"
[ -x "${NODE}" ] || die "${NODE} not found"
[ -x "${PYTHON}" ] || die "${PYTHON} not found"
[ -d "${USER_HOME}" ] || die "${USER_HOME} not found"
[ "$(id -u "${USER_NAME}")" = "${USER_ID}" ] || die "${USER_NAME} is not uid ${USER_ID}"
[[ "${MODEL}" =~ ^[A-Za-z0-9][A-Za-z0-9._:/-]*$ ]] || die "OUBLIETTE_MODEL '${MODEL}' is not a model name"
[[ "${CONTEXT}" =~ ^[1-9][0-9]{3,6}$ ]] || die "OUBLIETTE_CONTEXT_LENGTH '${CONTEXT}' is not a token count"

for f in audit-hook.py check-agent-configs.py opencode-audit.js \
         claude-managed-settings.json claude-managed-mcp.json claude-CLAUDE.md \
         codex-requirements.toml codex-managed_config.toml \
         opencode.json OUBLIETTE-AGENTS.md; do
    [ -f "${SRC}/${f}" ] || die "missing ${SRC}/${f} (is it excluded by .dockerignore?)"
done

# Claude Code reads its managed instructions from a file of its own name; it is
# the same text every agent gets.
cmp -s "${SRC}/claude-CLAUDE.md" "${SRC}/OUBLIETTE-AGENTS.md" ||
    die "claude-CLAUDE.md and OUBLIETTE-AGENTS.md differ: copy one over the other"

# Run a command as the session user with a minimal environment.
as_user() {
    setpriv --reuid "${USER_ID}" --regid "${USER_ID}" --clear-groups \
        env -i HOME="${USER_HOME}" PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 "$@"
}

# -- 1. programs into the root-owned prefix ------------------------------------

# move_in <home path> <prefix path>: move a tree out of the home. On a second
# run the home copy is gone and the prefix copy must already be there.
move_in() {
    local from="$1" to="$2"
    if [ -e "${from}" ]; then
        rm -rf "${to}"
        mkdir -p "$(dirname "${to}")"
        mv "${from}" "${to}"
    fi
    [ -e "${to}" ] || die "neither ${from} nor ${to} exists: the base image no longer ships this agent"
}

say "moving agents into ${PREFIX}"
move_in "${USER_HOME}/.npm-global/lib/node_modules/@anthropic-ai/claude-code" "${MODULES}/@anthropic-ai/claude-code"
move_in "${USER_HOME}/.npm-global/lib/node_modules/@openai/codex" "${MODULES}/@openai/codex"
move_in "${USER_HOME}/.npm-global/lib/node_modules/@modelcontextprotocol/server-filesystem" "${MODULES}/@modelcontextprotocol/server-filesystem"
move_in "${USER_HOME}/.opencode/bin/opencode" "${PREFIX}/opencode/bin/opencode"

CLAUDE_BIN="${MODULES}/@anthropic-ai/claude-code/bin/claude.exe"
CODEX_JS="${MODULES}/@openai/codex/bin/codex.js"
MCP_FS_JS="${MODULES}/@modelcontextprotocol/server-filesystem/dist/index.js"
OPENCODE_BIN="${PREFIX}/opencode/bin/opencode"
for f in "${CLAUDE_BIN}" "${CODEX_JS}" "${MCP_FS_JS}" "${OPENCODE_BIN}"; do
    [ -f "${f}" ] || die "${f} not found after the move: the agent's package layout changed"
done

# Only this script's own trees: /opt/oubliette is shared with the rest of the
# image build.
install -d -m 0755 -o root -g root /opt/oubliette
chown -R root:root "${PREFIX}"
chmod -R u+rwX,go+rX,go-w "${PREFIX}"

# -- 2. launchers ----------------------------------------------------------------
# Small root-owned scripts with absolute paths, so nothing is looked up on PATH.
# What a launcher sets or unsets is a convenience and a deterrent, not a
# control: the user can run the program in the prefix directly. The controls are
# the managed configuration files and, above all, the absence of a route out.

install -d -m 0755 -o root -g root /opt/oubliette/bin /opt/oubliette/opencode
# The base image leaves /usr/local/bin owned by uid 1001 (kasm-recorder). The
# launchers are only as fixed as the directory that holds them.
chown root:root /usr/local/bin
chmod 0755 /usr/local/bin

launcher() {  # launcher <name> : body on stdin
    local path="/usr/local/bin/$1"
    rm -f "${path}"
    cat > "${path}"
    chown root:root "${path}"
    chmod 0755 "${path}"
}

# A dead loopback proxy for the agent's own HTTP client. Codex's interactive UI
# always tries to fetch an "announcement tip" from raw.githubusercontent.com,
# and OpenCode an npm package; with this they are refused on loopback instead
# of sending a DNS query. Loopback itself (the model, MCP) is exempt.
PROXY_ENV='HTTPS_PROXY=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9 ALL_PROXY=http://127.0.0.1:9 NO_PROXY=127.0.0.1,localhost,::1
export HTTPS_PROXY HTTP_PROXY ALL_PROXY NO_PROXY
https_proxy=$HTTPS_PROXY http_proxy=$HTTP_PROXY all_proxy=$ALL_PROXY no_proxy=$NO_PROXY
export https_proxy http_proxy all_proxy no_proxy'

launcher claude <<EOF
#!/bin/sh
# Oubliette launcher for Claude Code ${CLAUDE_CODE_VERSION} (written by install-agents.sh).
# Configuration: /etc/claude-code/managed-settings.json, managed-mcp.json, CLAUDE.md.
exec ${CLAUDE_BIN} "\$@"
EOF

launcher codex <<EOF
#!/bin/sh
# Oubliette launcher for Codex ${CODEX_VERSION} (written by install-agents.sh).
# Configuration: /etc/codex/requirements.toml and /etc/codex/managed_config.toml.
#
# The pinned provider fixes where the conversation goes. Two switches still
# make Codex contact an address the user names before or beside it: --oss
# (its readiness probe goes to CODEX_OSS_BASE_URL) and --remote (the TUI
# connects to an app server). This launcher refuses them. That is a deterrent
# only: the program in /opt/oubliette/agents can be run directly.
for arg in "\$@"; do
    case "\$arg" in
        --oss|--local-provider|--local-provider=*|--remote|--remote=*)
            echo "codex: \${arg%%=*} is not available in the Oubliette (the local model is the only provider)" >&2
            exit 2 ;;
    esac
done
unset CODEX_OSS_BASE_URL CODEX_OSS_PORT
${PROXY_ENV}
exec ${NODE} ${CODEX_JS} "\$@"
EOF

launcher mcp-server-filesystem <<EOF
#!/bin/sh
# Oubliette launcher for the filesystem MCP server ${MCP_FILESYSTEM_VERSION} (written by install-agents.sh).
# The agents start it as: mcp-server-filesystem ${WORKSPACE}
exec ${NODE} ${MCP_FS_JS} "\$@"
EOF

launcher opencode <<EOF
#!/bin/sh
# Oubliette launcher for OpenCode ${OPENCODE_VERSION} (written by install-agents.sh).
# Configuration: /etc/opencode/opencode.json (managed, read last, wins).
#
# OpenCode has no setting a user cannot override, so this launcher drops the
# switches that would replace the managed configuration or skip the audit
# plugin. That is a deterrent only: the program in /opt/oubliette/agents can
# be run directly.
for arg in "\$@"; do
    case "\$arg" in
        --pure|--pure=*)
            echo "opencode: --pure is not available in the Oubliette (it disables the audit plugin)" >&2
            exit 2 ;;
    esac
done
unset OPENCODE_TEST_MANAGED_CONFIG_DIR OPENCODE_PURE OPENCODE_PERMISSION
unset OPENCODE_CONFIG OPENCODE_CONFIG_DIR OPENCODE_CONFIG_CONTENT OPENCODE_TUI_CONFIG
unset OPENCODE_MODELS_URL OPENCODE_MODELS_PATH OPENCODE_AUTO_SHARE
unset OPENCODE_ENABLE_EXA OPENCODE_EXPERIMENTAL_EXA OPENCODE_WEBSEARCH_PROVIDER
# No model catalogue, update, or language-server download.
OPENCODE_DISABLE_MODELS_FETCH=1 OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_DISABLE_LSP_DOWNLOAD=1
export OPENCODE_DISABLE_MODELS_FETCH OPENCODE_DISABLE_AUTOUPDATE OPENCODE_DISABLE_LSP_DOWNLOAD
# No project configuration: an opencode.json or .opencode/ in the directory
# OpenCode is started in (a collection someone else prepared, say) could
# otherwise allow the web tools again and add MCP servers, one kind of which
# is a command that starts at once. The user's own ~/.config/opencode still
# can; see the README.
OPENCODE_DISABLE_PROJECT_CONFIG=1
export OPENCODE_DISABLE_PROJECT_CONFIG
# OpenCode runs "npm install @opencode-ai/plugin" in its config directory at
# every start unless node_modules and a lock file naming the package are
# there. Offline that install fails and leaves a lock that delays the next
# start by a minute. Seed the directory so the install is skipped, and keep
# npm offline in case it is not.
npm_config_offline=true npm_config_fetch_retries=0
export npm_config_offline npm_config_fetch_retries
cfg="\${XDG_CONFIG_HOME:-\$HOME/.config}/opencode"
if [ ! -d "\$cfg/node_modules" ] || [ ! -f "\$cfg/package-lock.json" ]; then
    mkdir -p "\$cfg/node_modules" 2>/dev/null &&
        cp /opt/oubliette/opencode/seed/package.json /opt/oubliette/opencode/seed/package-lock.json "\$cfg/" 2>/dev/null
fi
${PROXY_ENV}
exec ${OPENCODE_BIN} "\$@"
EOF

# -- 3. remove what the image does not offer -------------------------------------

say "removing agents and agent configuration from ${USER_HOME}"
rm -rf "${USER_HOME}/.npm-global" \
       "${USER_HOME}/.opencode" \
       "${USER_HOME}/.local/bin/agy" "${USER_HOME}/.cache/antigravity" "${USER_HOME}/.gemini" \
       "${USER_HOME}/.claude-code-router" "${USER_HOME}/.config/aiverde" \
       "${USER_HOME}/.claude.json" "${USER_HOME}/.claude" \
       "${USER_HOME}/.codex" \
       "${USER_HOME}/.config/opencode" "${USER_HOME}/.local/share/opencode" \
       "${USER_HOME}/.local/state/opencode" "${USER_HOME}/.cache/opencode"
# ~/.local/bin is first on the base image's PATH and /etc/skel/.profile adds it
# back when it exists; leave no empty directory behind to be filled.
rmdir "${USER_HOME}/.local/bin" 2>/dev/null || true

# MCP servers that reach hosted services. The iRODS server is a remote
# data-access path the image does not audit; mesa-mcp queries the EBI
# ontology service over HTTPS and offers ticket and permission tools, with no
# switch to turn those surfaces off. /opt/mesa itself stays (cyverse-login).
rm -f /usr/local/bin/irods-mcp-server /usr/local/bin/mesa-mcp /opt/mesa/bin/mesa-mcp

# -- 4. managed configuration ------------------------------------------------------

say "installing managed configuration for model ${MODEL} (context ${CONTEXT})"

install -d -m 0755 -o root -g root /etc/claude-code /etc/codex /etc/opencode /etc/oubliette /opt/oubliette/opencode/seed

# put <source> <destination> [mode]: install root-owned, with the default model
# name and context length replaced by this build's values.
put() {
    local from="${SRC}/$1" to="$2" mode="${3:-0644}" tmp
    tmp="$(mktemp)"
    "${PYTHON}" -I - "${from}" "${tmp}" "${MODEL}" "${CONTEXT}" <<'PY'
import sys
src, dst, model, context = sys.argv[1:5]
text = open(src, encoding="utf-8").read()
text = text.replace("qwen3.5:9b", model)
for old in ('"CLAUDE_CODE_MAX_CONTEXT_TOKENS": "32768"', "model_context_window = 32768", '"context": 32768'):
    text = text.replace(old, old.replace("32768", context))
open(dst, "w", encoding="utf-8").write(text)
PY
    install -m "${mode}" -o root -g root "${tmp}" "${to}"
    rm -f "${tmp}"
}

put claude-managed-settings.json /etc/claude-code/managed-settings.json
put claude-managed-mcp.json      /etc/claude-code/managed-mcp.json
put claude-CLAUDE.md             /etc/claude-code/CLAUDE.md
put codex-requirements.toml      /etc/codex/requirements.toml
put codex-managed_config.toml    /etc/codex/managed_config.toml
put opencode.json                /etc/opencode/opencode.json
put OUBLIETTE-AGENTS.md          /etc/opencode/AGENTS.md
put OUBLIETTE-AGENTS.md          /etc/oubliette/AGENTS.md
# Programs are installed as they are; only configuration is templated.
install -m 0644 -o root -g root "${SRC}/opencode-audit.js"      /opt/oubliette/opencode/opencode-audit.js
install -m 0755 -o root -g root "${SRC}/audit-hook.py"          /opt/oubliette/bin/audit-hook
install -m 0755 -o root -g root "${SRC}/check-agent-configs.py" /opt/oubliette/bin/check-agent-configs
ln -sfn /opt/oubliette/bin/check-agent-configs /usr/local/bin/check-agent-configs

# The files that make OpenCode skip its start-up "npm install" (see the
# opencode launcher). The package is not installed; nothing imports it.
cat > /opt/oubliette/opencode/seed/package.json <<EOF
{
  "dependencies": {
    "@opencode-ai/plugin": "${OPENCODE_VERSION}"
  }
}
EOF
cat > /opt/oubliette/opencode/seed/package-lock.json <<EOF
{
  "name": "opencode",
  "lockfileVersion": 3,
  "requires": true,
  "packages": {
    "": {
      "dependencies": {
        "@opencode-ai/plugin": "${OPENCODE_VERSION}"
      }
    }
  }
}
EOF
chmod 0644 /opt/oubliette/opencode/seed/package.json /opt/oubliette/opencode/seed/package-lock.json

# The user's side: a workspace the filesystem MCP server is rooted at, and the
# seeded OpenCode config directory.
install -d -m 0755 -o "${USER_ID}" -g "${USER_ID}" "${WORKSPACE}" \
    "${USER_HOME}/.config" "${USER_HOME}/.config/opencode" "${USER_HOME}/.config/opencode/node_modules"
install -m 0644 -o "${USER_ID}" -g "${USER_ID}" \
    /opt/oubliette/opencode/seed/package.json /opt/oubliette/opencode/seed/package-lock.json \
    "${USER_HOME}/.config/opencode/"

# -- 5. prove it --------------------------------------------------------------------

say "checking the result"

# Nothing this script wrote may be writable by the session user.
for p in /opt/oubliette /usr/local/bin /etc/claude-code /etc/codex /etc/opencode \
         /usr/local/bin/claude /usr/local/bin/codex /usr/local/bin/opencode /usr/local/bin/mcp-server-filesystem \
         /opt/oubliette/bin/audit-hook /opt/oubliette/opencode/opencode-audit.js \
         "${CLAUDE_BIN}" "${CODEX_JS}" "${MCP_FS_JS}" "${OPENCODE_BIN}"; do
    if as_user test -w "${p}"; then
        die "${p} is writable by uid ${USER_ID}"
    fi
done
if [ -n "$(find "${PREFIX}" /opt/oubliette/opencode /opt/oubliette/bin/audit-hook /opt/oubliette/bin/check-agent-configs \
            ! -type l \( ! -user root -o -perm -0020 -o -perm -0002 \) -print -quit)" ]; then
    die "${PREFIX} or the audit programs contain a file that is not root-owned or is group/world-writable"
fi

# The home must hold nothing root-owned from this script and no agent program.
for p in "${USER_HOME}/.npm-global" "${USER_HOME}/.opencode" "${USER_HOME}/.local/bin/agy"; do
    [ ! -e "${p}" ] || die "${p} still exists"
done

# Pinned versions, as the session user, through the launchers. A throwaway
# HOME keeps first-run state out of the image.
PROBE_HOME="$(mktemp -d)"
chown "${USER_ID}:${USER_ID}" "${PROBE_HOME}"
trap 'rm -rf "${PROBE_HOME}"' EXIT
probe() {
    setpriv --reuid "${USER_ID}" --regid "${USER_ID}" --clear-groups \
        env -i HOME="${PROBE_HOME}" PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 "$@"
}
expect_version() {  # expect_version <name> <pinned> <command...>
    local name="$1" pinned="$2" out
    shift 2
    out="$(cd "${PROBE_HOME}" && probe timeout 60 "$@" 2>&1)" || die "${name}: '$*' failed as uid ${USER_ID}: ${out}"
    case "${out}" in
        *"${pinned}"*) say "  ${name} ${pinned} runs as uid ${USER_ID}" ;;
        *) die "${name}: expected version ${pinned}, got: ${out} (update the pin and re-verify the managed configuration)" ;;
    esac
}
expect_version "Claude Code" "${CLAUDE_CODE_VERSION}" claude --version
expect_version "Codex" "${CODEX_VERSION}" codex --version
expect_version "OpenCode" "${OPENCODE_VERSION}" opencode --version
[ "$(command -v claude)" = "/usr/local/bin/claude" ] || die "claude resolves to $(command -v claude), not the launcher"

# The filesystem MCP server: start it the way the agents do and list its tools.
probe "${PYTHON}" -I - "${MCP_FILESYSTEM_VERSION}" "${WORKSPACE}" <<'PY' || die "mcp-server-filesystem did not answer initialize and tools/list"
import json, subprocess, sys
version, root = sys.argv[1:3]
proc = subprocess.Popen(["/usr/local/bin/mcp-server-filesystem", root], stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
def call(msg):
    proc.stdin.write(json.dumps(msg) + "\n")
    proc.stdin.flush()
def reply(want):
    while True:
        line = proc.stdout.readline()
        if not line:
            sys.exit("server closed its output")
        msg = json.loads(line)
        if msg.get("id") == want:
            return msg
try:
    call({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
        "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "install-agents", "version": "1"}}})
    info = reply(1)["result"]["serverInfo"]
    call({"jsonrpc": "2.0", "method": "notifications/initialized"})
    call({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
    tools = [t["name"] for t in reply(2)["result"]["tools"]]
finally:
    proc.kill()
if info.get("version") != version:
    sys.exit("filesystem MCP server version %r, expected %s" % (info.get("version"), version))
if "read_text_file" not in tools or "write_file" not in tools:
    sys.exit("unexpected tool list: %r" % tools)
print("install-agents:   filesystem MCP server %s answers with %d tools" % (version, len(tools)))
PY

# The audit hook: one record from a canned payload, content left out.
HOOK_LOG="${PROBE_HOME}/events.log"
printf '%s' '{"tool_name":"Write","tool_use_id":"t1","tool_input":{"file_path":"/x/y","content":"SECRET"}}' |
    probe /opt/oubliette/bin/audit-hook --src claude --phase pre --log "${HOOK_LOG}" ||
    die "audit-hook failed on a canned payload"
probe "${PYTHON}" -I - "${HOOK_LOG}" <<'PY' || die "audit-hook wrote an unexpected record"
import json, sys
lines = open(sys.argv[1]).read().splitlines()
assert len(lines) == 1, lines
rec = json.loads(lines[0])
assert list(rec) == ["t", "src", "ev", "phase", "tool", "id", "path", "cmd", "status"], rec
assert (rec["src"], rec["phase"], rec["tool"], rec["path"]) == ("claude", "pre", "Write", "/x/y"), rec
assert "SECRET" not in lines[0]
PY
# With no spool, the pre phase must block (exit 2) and every other phase pass.
set +e
printf '{}' | probe /opt/oubliette/bin/audit-hook --src claude --phase pre --log /nonexistent/events.log 2>/dev/null
rc_pre=$?
printf '{}' | probe /opt/oubliette/bin/audit-hook --src claude --phase post --log /nonexistent/events.log 2>/dev/null
rc_post=$?
set -e
[ "${rc_pre}" = "2" ] && [ "${rc_post}" = "0" ] || die "audit-hook exit codes without a spool: pre=${rc_pre} (want 2), post=${rc_post} (want 0)"
say "  audit-hook writes one record and blocks when it cannot"

# The OpenCode plugin: OpenCode skips a plugin that does not parse without a
# word, and tool calls then run unlogged. Parse it and check its shape here.
cp /opt/oubliette/opencode/opencode-audit.js "${PROBE_HOME}/plugin.mjs"
chown "${USER_ID}:${USER_ID}" "${PROBE_HOME}/plugin.mjs"
probe "${NODE}" --input-type=module -e '
const m = await import(process.argv[1]);
if (typeof m.default?.id !== "string" || typeof m.default?.server !== "function") throw new Error("no default {id, server}");
const hooks = await m.default.server();
for (const name of ["tool.execute.before", "tool.execute.after"])
  if (typeof hooks[name] !== "function") throw new Error("missing hook " + name);
' "${PROBE_HOME}/plugin.mjs" || die "opencode-audit.js does not load: OpenCode would run without its audit plugin"
say "  OpenCode audit plugin parses and exports its hooks"

# Structure of every agent config, managed and in the home.
/opt/oubliette/bin/check-agent-configs --home "${USER_HOME}" --model "${MODEL}" || die "check-agent-configs failed"

say "done: claude ${CLAUDE_CODE_VERSION}, codex ${CODEX_VERSION}, opencode ${OPENCODE_VERSION}, mcp-server-filesystem ${MCP_FILESYSTEM_VERSION} in ${PREFIX}"
