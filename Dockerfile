# NEO-CODER — coding agent you drive from your phone.
# Codex CLI (OpenAI's open-source agent) + a browser terminal + free model APIs.
# FreeLLMAPI gateway: speaks the Responses API Codex needs and translates it to
# the provider's chat API. Built here; its state is rebuilt from env at boot.
FROM node:22-bookworm-slim AS gateway
RUN apt-get update && apt-get install -y --no-install-recommends \
      git ca-certificates python3 make g++ && \
    rm -rf /var/lib/apt/lists/*
RUN git clone --depth 1 https://github.com/tashfeenahmed/freellmapi.git /app
WORKDIR /app
RUN npm ci --no-audit --no-fund && npm run build -w server

FROM node:22-bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    CODEX_HOME=/home/node/.codex \
    WORKSPACE=/home/node/work \
    NPM_CONFIG_UPDATE_NOTIFIER=false

RUN apt-get update && apt-get install -y --no-install-recommends \
      git curl ca-certificates ripgrep less nano jq procps python3 unzip \
      make g++ openssh-client && \
    rm -rf /var/lib/apt/lists/*

# ttyd (browser terminal) — static build, pinned
RUN curl -fsSL -o /usr/local/bin/ttyd \
      https://github.com/tsl0922/ttyd/releases/download/1.7.7/ttyd.x86_64 && \
    chmod +x /usr/local/bin/ttyd && ttyd --version

# Codex CLI — Rust binary, ~130 MB RAM, works with any OpenAI-compatible API.
RUN npm i -g @openai/codex@0.179.0

# Mongo backup helper (optional feature, only used when MONGODB_URI is set)
RUN mkdir -p /opt/sync && cd /opt/sync && npm init -y >/dev/null && npm i mongodb@6 --no-audit --no-fund

COPY --from=gateway /app /app
# better-sqlite3 is native: rebuild it against this image's Node, not the
# builder's, or the gateway's database calls fail at runtime.
RUN cd /app && npm rebuild better-sqlite3 --no-audit --no-fund && chown -R node:node /app
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY mongo-sync.mjs /opt/sync/mongo-sync.mjs
RUN chmod +x /usr/local/bin/entrypoint.sh

USER node
WORKDIR /home/node
EXPOSE 10000
CMD ["/usr/local/bin/entrypoint.sh"]
