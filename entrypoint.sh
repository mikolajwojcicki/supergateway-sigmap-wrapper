#!/bin/sh
# Bridge the stdio-only sigmap MCP server to a remote Streamable HTTP endpoint
# using supergateway. sigmap speaks MCP over stdio only, so supergateway spawns
# `sigmap --mcp` and re-exposes it as HTTP.
#
# sigmap operates on its current working directory, so we run it inside the
# bind-mounted WORKSPACE and (optionally) build an initial index there.
set -eu

PORT="${PORT:-8765}"
MCP_PATH="${MCP_PATH:-/mcp}"
LOG_LEVEL="${LOG_LEVEL:-info}"
STATEFUL="${STATEFUL:-false}"
SESSION_TIMEOUT="${SESSION_TIMEOUT:-60000}"
WORKSPACE="${WORKSPACE:-/workspace}"
AUTO_INDEX="${AUTO_INDEX:-true}"

if ! cd "${WORKSPACE}" 2>/dev/null; then
  echo "[entrypoint] ERROR: workspace '${WORKSPACE}' is not accessible." >&2
  exit 1
fi

# sigmap needs read/write here to store its index/context files. In rootless
# podman, run with --userns=keep-id so mounted files map to this user (uid $(id -u)).
if [ -w "${WORKSPACE}" ]; then
  echo "[entrypoint] workspace '${WORKSPACE}' is writable by uid $(id -u) (r/w OK)" >&2
else
  echo "[entrypoint] WARNING: '${WORKSPACE}' is NOT writable by uid $(id -u)." >&2
  echo "[entrypoint]          Rootless fix: podman run --userns=keep-id -v <path>:${WORKSPACE} ..." >&2
fi

# Build an initial sigmap index so MCP tools return real data immediately.
# Non-fatal: the server still starts if indexing fails or the dir is empty.
if [ "${AUTO_INDEX}" = "true" ] && [ -n "$(ls -A "${WORKSPACE}" 2>/dev/null || true)" ]; then
  echo "[entrypoint] building initial sigmap index in '${WORKSPACE}' ..." >&2
  if sigmap >/tmp/sigmap-index.log 2>&1; then
    echo "[entrypoint] initial index complete" >&2
  else
    echo "[entrypoint] WARNING: initial index failed; see below" >&2
    tail -n 20 /tmp/sigmap-index.log >&2 || true
  fi
fi

# The stdio command supergateway wraps. Force sigmap's cwd to the workspace so it
# always indexes the mounted repo regardless of where the child is spawned.
STDIO_CMD="${STDIO_CMD:-sigmap --mcp}"

set -- \
  --stdio "cd \"${WORKSPACE}\" && exec ${STDIO_CMD}" \
  --outputTransport streamableHttp \
  --streamableHttpPath "${MCP_PATH}" \
  --port "${PORT}" \
  --logLevel "${LOG_LEVEL}" \
  --healthEndpoint /healthz \
  --cors

if [ "${STATEFUL}" = "true" ]; then
  set -- "$@" --stateful --sessionTimeout "${SESSION_TIMEOUT}"
fi

echo "[entrypoint] sigmap MCP over Streamable HTTP on 0.0.0.0:${PORT}${MCP_PATH} (workspace: ${WORKSPACE})" >&2

exec supergateway "$@"
