# Code intelligence MCP proxy (Podman)

One Podman/OCI image hosting two code-intelligence MCP servers behind one
unified local endpoint:

- [`sigmap`](https://github.com/manojmallick/sigmap)
- [`codebase-memory-mcp`](https://github.com/DeusData/codebase-memory-mcp)

## Architecture

Both servers speak stdio. Linux Foundation-hosted
[`agentgateway`](https://github.com/agentgateway/agentgateway) starts both
processes, federates their tool catalogs, and exposes one Streamable HTTP
endpoint. Tool names are prefixed to avoid collisions:

```
                                     ┌─stdio─▶ sigmap
Cursor ─HTTP─▶ agentgateway :8765 ───┤
                                     └─stdio─▶ codebase-memory-mcp
```

Both engines operate on the same read-write bind mount at `/workspace`.
Cursor sees `sigmap_*` and `memory_*` tools through
`http://localhost:8765/mcp`.

## Files

| File             | Purpose                                                        |
| ---------------- | -------------------------------------------------------------- |
| `Containerfile`    | Multi-stage Alpine build with checksum-verified server and gateway binaries. |
| `package.json`     | Pins `sigmap@8.9.1`.                                          |
| `agentgateway.yaml`| Federates both stdio servers behind the unified HTTP endpoint. |
| `entrypoint.sh`    | Indexes `/workspace`, renders the selected port, then launches the gateway. |

## Build

Built as a single squashed layer (`docker` format is required for the baked-in
`HEALTHCHECK` to be honored):

```bash
podman build --format docker --squash-all -t sigmap-mcp:latest .
```

## Run

Bind-mount the repository you want sigmap to index at `/workspace` (read-write —
sigmap stores its index/context files there):

```bash
podman run -d --name sigmap-mcp \
  --network=host \
  --userns=keep-id \
  -v /path/to/your/repo:/workspace \
  --restart unless-stopped \
  sigmap-mcp:latest
```

The unified endpoint is `http://localhost:8765/mcp`.

On startup, the container builds both the sigmap index and codebase-memory graph
so tools return real data immediately. Disable both startup indexes with
`-e AUTO_INDEX=false`.

It also starts without a mount — tools just report "no context":

```bash
podman run --rm --network=host --name sigmap-mcp sigmap-mcp:latest
```

> Port **8765** is the default because some Cursor team/enterprise MCP policies
> allowlist that local port. Override with `-e PORT=...` if you need a different one.

### File access & permissions (rootless podman)

`--userns=keep-id` maps your host user into the container so bind-mounted files
are readable **and writable** by sigmap. On this host (uid/gid `1000`, matching the
image's `node` user) files map cleanly and generated index files come back owned by
you. If your host uid isn't `1000`, force the mapping onto the `node` user with
`--userns=keep-id:uid=1000,gid=1000`. Rootful podman doesn't need `keep-id`.

### Networking notes

- **Rootless without a network helper:** if `podman run -p ...` fails with
  `could not find slirp4netns` (and `pasta` isn't installed either), run with the
  host network instead — the server binds directly to the host's port:

  ```bash
  podman run --rm --network=host --name sigmap-mcp sigmap-mcp:latest
  ```

- **Behind an HTTP proxy:** if `http_proxy`/`https_proxy` are set on the host,
  local `curl` tests may be hijacked by the proxy. Bypass it with `--noproxy '*'`
  (see the test below). The container's own healthcheck already avoids the proxy.

## Configuration (env vars)

| Variable          | Default        | Description                                   |
| ----------------- | -------------- | --------------------------------------------- |
| `PORT`            | `8765`         | HTTP listen port.                             |
| `WORKSPACE`       | `/workspace`   | Directory sigmap runs in (mount your repo here). |
| `AUTO_INDEX`      | `true`         | Build both indexes on startup when the mount is non-empty. |
| `CBM_CACHE_DIR`   | `/workspace/.codebase-memory-cache` | Persistent graph database location. |
| `CBM_ALLOWED_ROOT`| `/workspace`   | Prevent codebase-memory from indexing outside the mount. |

Example:

```bash
podman run -d --network=host -e AUTO_INDEX=false \
  -v "$PWD":/workspace --userns=keep-id --name sigmap-mcp sigmap-mcp:latest
```

## Quick test

Initialize an MCP session (add `--noproxy '*'` if you are behind an HTTP proxy):

```bash
curl -sS --noproxy '*' http://127.0.0.1:8765/mcp \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"0"}}}'
```

The response identifies `agentgateway` and advertises its MCP capabilities.

The response also carries an `mcp-session-id` header; reuse it (plus a
`notifications/initialized` POST) to call `tools/list`, which returns 33
prefixed tools from both sigmap and codebase-memory.

## Use from Cursor

Add the unified URL to `~/.cursor/mcp.json` (global) or `.cursor/mcp.json`
(project), then enable it under Settings → Tools & MCP:

```json
{
  "mcpServers": {
    "sigmap": {
      "url": "http://localhost:8765/mcp"
    }
  }
}
```

Verify from the CLI with `cursor-agent mcp list` (expect `sigmap: ready`). Its
tools are namespaced as `sigmap_<tool>` and `memory_<tool>`.

## Gateway dependency

The image pins `agentgateway` to a specific release and verifies the official
Linux binary with SHA-256 during the build. Agentgateway is an Apache-2.0 Rust
project hosted by the Linux Foundation. Its release images are signed with
Cosign, and the standalone binary is built for musl so it runs directly in the
Alpine image. Optional admin, metrics, and readiness listeners are disabled;
the configured MCP port is the image's only network listener.

## How indexing works

Both servers run inside the mounted `/workspace`. The container builds their
indexes on startup. To refresh manually:

```bash
podman exec -w /workspace sigmap-mcp sigmap
podman exec -w /workspace sigmap-mcp \
  codebase-memory-mcp cli index_repository '{"repo_path":"/workspace"}'
```

Generated artifacts (`.github/copilot-instructions.md`, `.context/`, `PROJECT_MAP.md`)
and the codebase-memory cache are written into your mounted repo and, thanks to
`--userns=keep-id`, are owned by your host user.
