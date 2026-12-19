# NEO-CODER — coding agent you drive from your phone.
# Codex CLI + a browser terminal + FreeLLMAPI (many free model APIs behind one
# /v1 endpoint, with automatic failover) so the agent keeps going when one
# free tier runs out.
# Signed: NABIL (NEO)

ARG FREELLMAPI_VERSION=v0.16.77

# ---- stage 1: npm-only installs (the FreeLLMAPI runtime image ships no npm) ----
FROM node:24-alpine AS tools
RUN npm i -g @openai/codex@0.179.0 --no-audit --no-fund && \
    mkdir -p /opt/sync && cd /opt/sync && npm init -y >/dev/null && \
    npm i mongodb@6.22.0 --no-audit --no-fund

# ---- stage 2: FreeLLMAPI image (Alpine, Node 24, server + dashboard in /app) ----
FROM ghcr.io/tashfeenahmed/freellmapi:${FREELLMAPI_VERSION}

USER root
RUN apk add --no-cache bash git curl ca-certificates ripgrep less nano jq procps \
      findutils coreutils util-linux python3 unzip openssh-client tini

# ttyd (browser terminal) — static musl build, pinned and checksum-verified
ARG TTYD_VERSION=1.7.7
ARG TTYD_SHA256=8a217c968aba172e0dbf3f34447218dc015bc4d5e59bf51db2f2cd12b7be4f55
RUN curl -fsSL -o /usr/local/bin/ttyd \
      "https://github.com/tsl0922/ttyd/releases/download/${TTYD_VERSION}/ttyd.x86_64" && \
    echo "${TTYD_SHA256}  /usr/local/bin/ttyd" | sha256sum -c - && \
    chmod +x /usr/local/bin/ttyd && ttyd --version

# Codex CLI — native musl binary, ~130 MB RAM
COPY --from=tools /usr/local/lib/node_modules/@openai /usr/local/lib/node_modules/@openai
RUN ln -sf /usr/local/lib/node_modules/@openai/codex/bin/codex.js /usr/local/bin/codex && \
    codex --version

# Mongo backup helper (only used when MONGODB_URI is set)
COPY --from=tools /opt/sync /opt/sync
COPY mongo-sync.mjs /opt/sync/mongo-sync.mjs
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

ENV CODEX_HOME=/home/node/.codex \
    WORKSPACE=/home/node/work \
    FREEAPI_DB_PATH=/home/node/.freellmapi/freeapi.db \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    NODE_ENV=production

USER node
WORKDIR /home/node
# The terminal answers 401 without credentials when it is up; that (or 200)
# means ttyd is serving. Anything else (connection refused, 5xx) is unhealthy.
HEALTHCHECK --interval=30s --timeout=5s --start-period=120s --retries=3 \
  CMD-SHELL code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 4 "http://127.0.0.1:${PORT:-10000}/" || echo 000); [ "$code" = "200" ] || [ "$code" = "401" ]
EXPOSE 10000
ENTRYPOINT ["/sbin/tini", "--"]
CMD ["/usr/local/bin/entrypoint.sh"]
