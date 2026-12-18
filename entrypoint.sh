#!/usr/bin/env bash
# NEO-CODER startup: config -> restore -> clone -> terminal.
set -uo pipefail

PORT="${PORT:-10000}"
WORKSPACE="${WORKSPACE:-/home/coder/work}"
CODEX_HOME="${CODEX_HOME:-/home/coder/.codex}"
TTYD_USER="${TTYD_USER:-coder}"
TTYD_PASSWORD="${TTYD_PASSWORD:-changeme}"
MODEL="${MODEL:-openai/gpt-oss-120b}"
PROVIDER="${PROVIDER:-groq}"
KEEPALIVE="${KEEPALIVE:-auto}"   # auto | always | off

log() { printf '[neo-coder] %s\n' "$*"; }

mkdir -p "$CODEX_HOME" "$WORKSPACE"

# ---------- 1. model provider config ----------
# Codex speaks the OpenAI wire format, so any free OpenAI-compatible API works.
cat > "$CODEX_HOME/config.toml" <<CFG
model = "$MODEL"
model_provider = "$PROVIDER"
approval_policy = "never"
sandbox_mode = "danger-full-access"
model_context_window = ${MODEL_CONTEXT_WINDOW:-131072}
model_max_output_tokens = ${MODEL_MAX_OUTPUT:-32768}

[model_providers.groq]
name = "Groq (free)"
base_url = "https://api.groq.com/openai/v1"
env_key = "GROQ_API_KEY"
wire_api = "responses"

[model_providers.freellmapi]
name = "FreeLLMAPI (optional)"
base_url = "http://127.0.0.1:3001/v1"
env_key = "FREELLMAPI_KEY"
wire_api = "responses"
CFG

# ---------- 1b. does the model API answer? ----------
if [ -n "${GROQ_API_KEY:-}" ] && [ "$PROVIDER" = "groq" ]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 \
    -H "Authorization: Bearer ${GROQ_API_KEY}" https://api.groq.com/openai/v1/models)
  log "groq models endpoint: HTTP $code"
fi

# ---------- 2. restore agent state from MongoDB (optional) ----------
if [ -n "${MONGODB_URI:-}" ]; then
  log "restoring state from MongoDB"
  node /opt/sync/mongo-sync.mjs restore || log "restore skipped"
fi

# ---------- 3. workspace from git ----------
# The container filesystem is wiped on every restart, so the repo is cloned
# fresh on boot and every change is pushed back. GitHub is the real disk.
if [ -n "${GITHUB_REPO:-}" ] && [ -n "${GITHUB_TOKEN:-}" ]; then
  REPO_URL="https://x-access-token:${GITHUB_TOKEN}@github.com/${GITHUB_REPO}.git"
  if [ -d "$WORKSPACE/.git" ]; then
    git -C "$WORKSPACE" pull --rebase --autostash || log "pull failed, using local copy"
  elif [ -z "$(ls -A "$WORKSPACE" 2>/dev/null)" ]; then
    git clone "$REPO_URL" "$WORKSPACE" || log "clone failed"
  fi
fi
git config --global user.name  "${GIT_AUTHOR_NAME:-neo-coder}"
git config --global user.email "${GIT_AUTHOR_EMAIL:-neo-coder@users.noreply.github.com}"
git config --global --add safe.directory "$WORKSPACE" 2>/dev/null

# ---------- 4. autosave: push work so a restart never loses it ----------
autosave() {
  [ -d "$WORKSPACE/.git" ] || return 0
  if [ -n "$(git -C "$WORKSPACE" status --porcelain)" ]; then
    git -C "$WORKSPACE" add -A
    git -C "$WORKSPACE" commit -q -m "autosave $(date -u +%Y-%m-%dT%H:%M:%SZ)" || true
    git -C "$WORKSPACE" push -q origin HEAD || log "push failed"
  fi
}

# ---------- 5. Mongo snapshot of the agent state (optional) ----------
if [ -n "${MONGODB_URI:-}" ]; then
  ( while true; do sleep 600; node /opt/sync/mongo-sync.mjs backup >/dev/null 2>&1; done ) &
fi

# ---------- 6. keep-alive ----------
# Render free sleeps after 15 min without inbound traffic. In "auto" mode the
# ping only runs while the agent is in use, so the workspace's 750 free
# instance hours a month are not burned 24/7.
keepalive() {
  [ "$KEEPALIVE" = "off" ] && return 0
  local url="${RENDER_EXTERNAL_URL:-}"
  [ -z "$url" ] && return 0
  while true; do
    sleep 300
    if [ "$KEEPALIVE" = "always" ] || pgrep -x codex >/dev/null 2>&1 || \
       [ -n "$(find "$WORKSPACE" -newermt '-20 minutes' -type f 2>/dev/null | head -1)" ]; then
      curl -fsS -o /dev/null --max-time 30 "$url/" 2>/dev/null || true
      autosave
    fi
  done
}
keepalive &

# ---------- 7. self-test: prove the agent actually runs in this image ----------
log "codex version: $(codex --version 2>&1 | head -1)"
if [ -n "${GROQ_API_KEY:-}" ]; then
  raw=$(curl -s -m 40 https://api.groq.com/openai/v1/responses \
        -H "Authorization: Bearer ${GROQ_API_KEY}" -H "Content-Type: application/json" \
        -d "{\"model\":\"${MODEL}\",\"input\":\"Reply with the single word READY\"}" | tr '\n' ' ' | cut -c1-300)
  log "groq /v1/responses raw: $raw"
fi
log "node: $(node --version)  user: $(id -un)  workspace: $WORKSPACE"
if [ -n "${GROQ_API_KEY:-}" ]; then
  selftest=$(cd "$WORKSPACE" && timeout 90 codex exec --skip-git-repo-check \
      "Reply with the single word READY" < /dev/null 2>&1 | tail -4 | tr '\n' ' ' | cut -c1-400)
  log "codex self-test: $selftest"
fi

# ---------- 8. the terminal ----------
# -W is required: ttyd is read-only by default, so without it every keypress is
# dropped and the terminal looks dead.
log "starting terminal on :$PORT (model=$PROVIDER/$MODEL, keepalive=$KEEPALIVE)"
cd "$WORKSPACE"
exec ttyd -W -p "$PORT" -i 0.0.0.0 -c "${TTYD_USER}:${TTYD_PASSWORD}" -t fontSize=14 \
     bash -lc 'cd "$WORKSPACE" 2>/dev/null; clear; echo "NEO-CODER ready. Type: codex"; echo; exec bash -l'
