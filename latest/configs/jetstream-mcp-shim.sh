#!/usr/bin/env bash
# Launcher shim for jetstream-mcp, installed at /usr/local/bin/jetstream-mcp.
# The real binary is /usr/local/libexec/jetstream-mcp
# (https://gitlab.com/jetstream-cloud/jetstream2/jetstream-mcp).
#
# jetstream-mcp serves the Jetstream2 documentation with no credentials, and
# adds OpenStack tools when it finds a complete credential set in its --os-*
# flags or the matching OS_* environment variables (what a Jetstream2 openrc
# exports). It exits before the MCP handshake when those variables are empty,
# incomplete, or mix the application-credential and password sets, and every
# agent CLI then shows the server as failed, docs included. So this shim:
#   - drops empty OS_* variables;
#   - keeps one complete set (application credential first, else password);
#   - otherwise drops the credential variables and serves the docs only.
# Credentials passed as --os-* flags are left alone.
#
# It also caps the server's worker threads. Its Tokio runtime starts one
# worker per CPU it can see: in a container without a CPU limit that is
# every CPU of the node (258 threads on a 255-core host), in every agent
# that starts it, against the container's pids limit (4096 in VICE). Two
# workers are plenty for an MCP server; JETSTREAM_MCP_WORKER_THREADS
# overrides that.
#
# To give an agent the OpenStack tools, source your Jetstream2 openrc (the
# application-credential one from Horizon) in the shell before starting it.
# Some tools change or delete live resources in your allocation.

real=/usr/local/libexec/jetstream-mcp
if [ ! -x "$real" ]; then
  echo "jetstream-mcp: not installed in this image ($(uname -m) has no build); use the hosted jetstream-auth server instead" >&2
  exit 1
fi

for v in $(compgen -e | grep '^OS_'); do
  [ -z "${!v}" ] && unset "$v"
done

appcred_vars="OS_APPLICATION_CREDENTIAL_ID OS_APPLICATION_CREDENTIAL_SECRET"
password_vars="OS_USERNAME OS_PASSWORD OS_PROJECT_NAME OS_USER_DOMAIN_NAME OS_PROJECT_DOMAIN_NAME"
# shellcheck disable=SC2086
if [ -n "${OS_AUTH_URL:-}" ] && [ -n "${OS_APPLICATION_CREDENTIAL_ID:-}" ] && [ -n "${OS_APPLICATION_CREDENTIAL_SECRET:-}" ]; then
  unset $password_vars
elif [ -n "${OS_AUTH_URL:-}" ] && [ -n "${OS_USERNAME:-}" ] && [ -n "${OS_PASSWORD:-}" ] && [ -n "${OS_PROJECT_NAME:-}" ]; then
  unset $appcred_vars
else
  if [ -n "$(compgen -e | grep -E '^OS_(AUTH_URL|APPLICATION_CREDENTIAL_|USERNAME|PASSWORD|PROJECT_NAME)')" ]; then
    echo "jetstream-mcp: no complete OpenStack credential set in the environment; serving the Jetstream2 docs only" >&2
  fi
  unset OS_AUTH_URL $appcred_vars $password_vars
fi

threads=${JETSTREAM_MCP_WORKER_THREADS:-2}
case "$threads" in
  ''|*[!0-9]*|0) threads=2 ;;
esac
export TOKIO_WORKER_THREADS="$threads"

exec "$real" "$@"
