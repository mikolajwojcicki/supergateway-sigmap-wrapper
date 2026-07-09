# syntax=docker/dockerfile:1

##############################################
# Stage 1 - install pinned node dependencies
##############################################
FROM node:22-alpine AS deps

WORKDIR /app

# Copy only the manifest first so dependency install is cached independently
# of any later file changes.
COPY package.json ./

# sigmap + supergateway are both small, zero/low-dependency packages.
# Install production deps only and drop the npm cache to keep the layer lean.
RUN npm install --omit=dev --no-audit --no-fund \
    && npm cache clean --force

##############################################
# Stage 2 - minimal runtime image
##############################################
FROM node:22-alpine AS runtime

# tini gives us a proper init as PID 1 so child MCP processes spawned per
# session by supergateway are reaped and signals propagate cleanly.
RUN apk add --no-cache tini

ENV NODE_ENV=production \
    PATH="/app/node_modules/.bin:${PATH}" \
    PORT=8765 \
    MCP_PATH=/mcp \
    LOG_LEVEL=info \
    STATEFUL=false \
    SESSION_TIMEOUT=60000 \
    WORKSPACE=/workspace \
    AUTO_INDEX=true

# Install app under /app, but sigmap operates on the mounted /workspace.
WORKDIR /app

COPY --from=deps /app/node_modules ./node_modules
COPY package.json ./
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh \
    && mkdir -p /workspace && chown node:node /workspace

# node:alpine ships an unprivileged `node` user (uid 1000); run as it.
# Bind-mount your repo at /workspace; sigmap reads/writes its index there.
USER node
WORKDIR /workspace

EXPOSE 8765

# Node-based probe: http.get ignores proxy env vars, so it works even when the
# host injects http_proxy/https_proxy into the container.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD node -e "require('http').get('http://127.0.0.1:'+(process.env.PORT||8765)+'/healthz',r=>process.exit(r.statusCode===200?0:1)).on('error',()=>process.exit(1))"

ENTRYPOINT ["/sbin/tini", "--", "/usr/local/bin/entrypoint.sh"]
