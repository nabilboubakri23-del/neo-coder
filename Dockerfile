# NEO-CODER — coding agent you drive from your phone.
# Codex CLI (OpenAI's open-source agent) + a browser terminal + free model APIs.
FROM node:22-bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    CODEX_HOME=/home/coder/.codex \
    WORKSPACE=/home/coder/work \
    NPM_CONFIG_UPDATE_NOTIFIER=false

RUN apt-get update && apt-get install -y --no-install-recommends \
      git curl ca-certificates ripgrep less nano jq procps python3 unzip \
      openssh-client && \
    rm -rf /var/lib/apt/lists/*

# ttyd (browser terminal) — static build, pinned
RUN curl -fsSL -o /usr/local/bin/ttyd \
      https://github.com/tsl0922/ttyd/releases/download/1.7.7/ttyd.x86_64 && \
    chmod +x /usr/local/bin/ttyd && ttyd --version

# Codex CLI — Rust binary, ~130 MB RAM, works with any OpenAI-compatible API.
RUN npm i -g @openai/codex@0.179.0

# Mongo backup helper (optional feature, only used when MONGODB_URI is set)
RUN mkdir -p /opt/sync && cd /opt/sync && npm init -y >/dev/null && npm i mongodb@6 --no-audit --no-fund

RUN useradd -m -u 1000 coder
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY mongo-sync.mjs /opt/sync/mongo-sync.mjs
RUN chmod +x /usr/local/bin/entrypoint.sh

USER coder
WORKDIR /home/coder
EXPOSE 10000
CMD ["/usr/local/bin/entrypoint.sh"]
