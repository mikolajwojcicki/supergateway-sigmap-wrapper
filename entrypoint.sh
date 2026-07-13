#!/bin/sh
# Pre-index a shared workspace, then expose both stdio MCP servers through one
# agentgateway Streamable HTTP endpoint.
set -eu

WORKSPACE="${WORKSPACE:-/workspace}"
AUTO_INDEX="${AUTO_INDEX:-true}"
PORT="${PORT:-8765}"

case "${PORT}" in
  ''|*[!0-9]*)
    echo "[entrypoint] ERROR: PORT must be an integer from 1 to 65535." >&2
    exit 1
    ;;
esac
if [ "${PORT}" -lt 1 ] || [ "${PORT}" -gt 65535 ]; then
  echo "[entrypoint] ERROR: PORT must be an integer from 1 to 65535." >&2
  exit 1
fi

if ! cd "${WORKSPACE}" 2>/dev/null; then
  echo "[entrypoint] ERROR: workspace '${WORKSPACE}' is not accessible." >&2
  exit 1
fi

if [ -w "${WORKSPACE}" ]; then
  echo "[entrypoint] workspace '${WORKSPACE}' is writable by uid $(id -u) (r/w OK)" >&2
else
  echo "[entrypoint] ERROR: '${WORKSPACE}' is not writable by uid $(id -u)." >&2
  echo "[entrypoint]        Rootless fix: use --userns=keep-id with the bind mount." >&2
  exit 1
fi

mkdir -p "${CBM_CACHE_DIR}"

# Pre-index both engines so their tools are useful immediately. Failures remain
# non-fatal so diagnostics are still reachable through the MCP servers.
if [ "${AUTO_INDEX}" = "true" ] && [ -n "$(ls -A "${WORKSPACE}" 2>/dev/null || true)" ]; then
  echo "[entrypoint] building sigmap index..." >&2
  if sigmap >/tmp/sigmap-index.log 2>&1; then
    echo "[entrypoint] sigmap index complete" >&2
  else
    echo "[entrypoint] WARNING: sigmap indexing failed" >&2
    tail -n 20 /tmp/sigmap-index.log >&2 || true
  fi

  echo "[entrypoint] building codebase-memory graph..." >&2
  if codebase-memory-mcp cli index_repository \
      "{\"repo_path\":\"${WORKSPACE}\"}" >/tmp/codebase-memory-index.log 2>&1; then
    echo "[entrypoint] codebase-memory graph complete" >&2
  else
    echo "[entrypoint] WARNING: codebase-memory indexing failed" >&2
    tail -n 20 /tmp/codebase-memory-index.log >&2 || true
  fi
fi

AGENTGATEWAY_CONFIG=/tmp/agentgateway.yaml
sed "s/__PORT__/${PORT}/g" \
  /etc/agentgateway/config.yaml >"${AGENTGATEWAY_CONFIG}"

echo "[entrypoint] unified MCP endpoint: http://localhost:${PORT}/mcp" >&2
echo "[entrypoint] tool namespaces: sigmap_*, memory_*" >&2

exec agentgateway -f "${AGENTGATEWAY_CONFIG}"
