# syntax=docker/dockerfile:1

##############################################
# Stage 1 - install pinned node dependencies
##############################################
FROM node:22-alpine AS deps

WORKDIR /app

# Copy only the manifest first so dependency install is cached independently
# of any later file changes.
COPY package.json ./

# Install sigmap and drop the npm cache to keep the layer lean.
RUN npm install --omit=dev --no-audit --no-fund \
    && npm cache clean --force

##############################################
# Stage 2 - fetch verified codebase-memory MCP
##############################################
FROM alpine:3.22 AS codebase-memory

ARG CODEBASE_MEMORY_VERSION=0.9.0
ARG CODEBASE_MEMORY_SHA256=8459d5c9d1457f2c82de3de307ffc7641ecbba2dde893427be1e62eca8ef9b25

WORKDIR /tmp/codebase-memory

RUN apk add --no-cache ca-certificates curl \
    && curl -fsSL \
      "https://github.com/DeusData/codebase-memory-mcp/releases/download/v${CODEBASE_MEMORY_VERSION}/codebase-memory-mcp-linux-amd64-portable.tar.gz" \
      -o codebase-memory-mcp.tar.gz \
    && echo "${CODEBASE_MEMORY_SHA256}  codebase-memory-mcp.tar.gz" | sha256sum -c - \
    && tar -xzf codebase-memory-mcp.tar.gz \
    && chmod 0755 codebase-memory-mcp

##############################################
# Stage 3 - fetch verified MCP gateway
##############################################
FROM alpine:3.22 AS gateway

ARG AGENTGATEWAY_VERSION=1.3.1
ARG AGENTGATEWAY_SHA256=71531a8ccda1f09d258b46e92643a730a01366fb436e15062e99672e84cd907f

WORKDIR /tmp/agentgateway

# Official Linux release binaries are statically linked against musl, so they
# run in the Alpine runtime without additional compatibility libraries.
RUN apk add --no-cache ca-certificates curl \
    && curl -fsSL \
      "https://github.com/agentgateway/agentgateway/releases/download/v${AGENTGATEWAY_VERSION}/agentgateway-linux-amd64" \
      -o agentgateway \
    && echo "${AGENTGATEWAY_SHA256}  agentgateway" | sha256sum -c - \
    && chmod 0755 agentgateway

##############################################
# Stage 4 - minimal runtime image
##############################################
FROM node:22-alpine AS runtime

# agentgateway spawns both stdio servers. tini reaps children and forwards signals.
RUN apk add --no-cache git tini

ENV NODE_ENV=production \
    PATH="/app/node_modules/.bin:${PATH}" \
    PORT=8765 \
    WORKSPACE=/workspace \
    AUTO_INDEX=true \
    CBM_ALLOWED_ROOT=/workspace \
    CBM_CACHE_DIR=/workspace/.codebase-memory-cache

# Install app under /app, but sigmap operates on the mounted /workspace.
WORKDIR /app

COPY --from=deps /app/node_modules ./node_modules
COPY --from=codebase-memory /tmp/codebase-memory/codebase-memory-mcp /usr/local/bin/codebase-memory-mcp
COPY --from=gateway /tmp/agentgateway/agentgateway /usr/local/bin/agentgateway
COPY package.json ./
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY agentgateway.yaml /etc/agentgateway/config.yaml
RUN chmod +x /usr/local/bin/entrypoint.sh \
    && mkdir -p /workspace \
    && chown node:node /workspace

# node:alpine ships an unprivileged `node` user (uid 1000); run as it.
# Bind-mount your repo at /workspace; sigmap reads/writes its index there.
USER node
WORKDIR /workspace

EXPOSE 8765

# TCP probe avoids proxy environment variables and verifies the unified MCP
# listener is accepting connections.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD node -e "const s=require('net').connect(process.env.PORT||8765,'127.0.0.1',()=>{s.end();process.exit(0)});s.on('error',()=>process.exit(1))"

ENTRYPOINT ["/sbin/tini", "-g", "--", "/usr/local/bin/entrypoint.sh"]
