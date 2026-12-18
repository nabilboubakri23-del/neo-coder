#!/usr/bin/env bash
# NEO-CODER startup: config -> clone -> restore -> autosave -> terminal.
# Signed: NABIL (NEO)
set -uo pipefail

PORT="${PORT:-10000}"
WORKSPACE="${WORKSPACE:-/home/node/work}"
CODEX_HOME="${CODEX_HOME:-/home/node/.codex}"
TTYD_USER="${TTYD_USER:-coder}"
MODEL="${MODEL:-openai/gpt-oss-120b}"
MODEL_SMALL="${MODEL_SMALL:-openai/gpt-oss-20b}"
PROVIDER="${PROVIDER:-groq}"          # groq | custom
KEEPALIVE="${KEEPALIVE:-auto}"        # auto | always | off
AUTOSAVE_INTERVAL="${AUTOSAVE_INTERVAL:-300}"
SELFTEST="${SELFTEST:-1}"             # 1 = background check after the terminal is up
export WORKSPACE CODEX_HOME

log() { printf '[neo-coder] %s\n' "$*"; }

# ---------- 0. refuse to expose a full-access agent without a password ----------
if [ -z "${TTYD_PASSWORD:-}" ]; then
  log "FATAL: TTYD_PASSWORD is not set. The terminal is public and the agent has full access."
  log "Set TTYD_PASSWORD in Render -> Environment, then redeploy."
  exit 1
fi

mkdir -p "$CODEX_HOME" "$WORKSPACE"

# ---------- 1. model provider config ----------
# Codex speaks the OpenAI wire format, so any OpenAI-compatible API works.
# Main model by default; `codex -p small` switches to the lighter fallback
# when the free rate limit (tokens per minute) bites.
{
cat <<CFG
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
request_max_retries = 6
stream_max_retries = 6

[profiles.small]
model = "$MODEL_SMALL"
model_provider = "$PROVIDER"
CFG
if [ -n "${CUSTOM_BASE_URL:-}" ]; then
cat <<CFG

[model_providers.custom]
name = "Custom OpenAI-compatible"
base_url = "$CUSTOM_BASE_URL"
env_key = "CUSTOM_API_KEY"
wire_api = "${CUSTOM_WIRE_API:-chat}"
CFG
fi
} > "$CODEX_HOME/config.toml"

if [ "$PROVIDER" = "custom" ] && [ -z "${CUSTOM_BASE_URL:-}" ]; then
  log "WARNING: PROVIDER=custom but CUSTOM_BASE_URL is empty; codex will fail."
fi

# ---------- 1b. does the model API answer? (fast, no tokens spent) ----------
if [ "$PROVIDER" = "groq" ]; then
  if [ -n "${GROQ_API_KEY:-}" ]; then
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 \
      -H "Authorization: Bearer ${GROQ_API_KEY}" https://api.groq.com/openai/v1/models)
    log "groq models endpoint: HTTP $code"
  else
    log "WARNING: GROQ_API_KEY is not set; codex cannot talk to a model."
  fi
fi

# ---------- 2. git identity + credentials (token never written to disk) ----------
git config --global user.name  "${GIT_AUTHOR_NAME:-neo-coder}"
git config --global user.email "${GIT_AUTHOR_EMAIL:-neo-coder@users.noreply.github.com}"
git config --global --add safe.directory "$WORKSPACE" 2>/dev/null
git config --global pull.rebase true
if [ -n "${GITHUB_TOKEN:-}" ]; then
  # Read from the environment at call time, so .git/config holds a clean URL.
  git config --global credential.https://github.com.helper \
    '!f() { echo username=x-access-token; echo "password=${GITHUB_TOKEN}"; }; f'
fi

# ---------- 3. workspace from git (GitHub is the real disk) ----------
GIT_MODE=none   # none | readonly | sync
if [ -n "${GITHUB_REPO:-}" ]; then
  REPO_URL="https://github.com/${GITHUB_REPO}.git"
  if [ -n "${GITHUB_TOKEN:-}" ]; then GIT_MODE=sync; else GIT_MODE=readonly
    log "WARNING: GITHUB_REPO set without GITHUB_TOKEN: cloning read-only, nothing will be pushed."
  fi
  if [ -d "$WORKSPACE/.git" ]; then
    git -C "$WORKSPACE" pull --autostash || log "pull failed, using local copy"
  elif [ -z "$(ls -A "$WORKSPACE" 2>/dev/null)" ]; then
    git clone "$REPO_URL" "$WORKSPACE" || { log "clone failed (check GITHUB_REPO / token)"; GIT_MODE=none; }
  else
    log "workspace not empty and not a git repo; skipping clone"
    GIT_MODE=none
  fi
else
  log "no GITHUB_REPO: work is only kept if MONGODB_URI is set"
fi
export GIT_MODE

# ---------- 4. restore from MongoDB (after git, so it never blocks the clone) ----------
# Codex state is always restored. The workspace tarball is only used when git
# is not the disk; otherwise git already holds the code.
if [ -n "${MONGODB_URI:-}" ]; then
  log "restoring state from MongoDB"
  timeout 60 node /opt/sync/mongo-sync.mjs restore || log "restore skipped"
fi

# ---------- 5. save helpers ----------
LOCK=/tmp/neo-save.lock
autosave() {
  [ "$GIT_MODE" = "sync" ] && [ -d "$WORKSPACE/.git" ] || return 0
  (
    flock -w 60 9 || exit 0
    if [ -n "$(git -C "$WORKSPACE" status --porcelain)" ]; then
      git -C "$WORKSPACE" add -A
      git -C "$WORKSPACE" commit -q -m "autosave $(date -u +%Y-%m-%dT%H:%M:%SZ)" || true
    fi
    if [ -n "$(git -C "$WORKSPACE" log '@{u}..' --oneline 2>/dev/null)" ] || \
       ! git -C "$WORKSPACE" rev-parse '@{u}' >/dev/null 2>&1; then
      git -C "$WORKSPACE" push -q origin HEAD 2>/dev/null || {
        git -C "$WORKSPACE" pull -q --autostash && git -C "$WORKSPACE" push -q origin HEAD
      } || log "push failed"
    fi
  ) 9>"$LOCK"
}
mongo_backup() {
  [ -n "${MONGODB_URI:-}" ] || return 0
  timeout "${1:-120}" node /opt/sync/mongo-sync.mjs backup >/dev/null 2>&1 || log "mongo backup failed"
}

# ---------- 6. background loops ----------
# Autosave runs on its own, whatever KEEPALIVE is set to.
( while true; do sleep "$AUTOSAVE_INTERVAL"; autosave; done ) &
if [ -n "${MONGODB_URI:-}" ]; then
  ( while true; do sleep 600; mongo_backup; done ) &
fi

# Render free sleeps after 15 min without inbound traffic. In "auto" mode the
# ping only runs while the agent is in use, so the 750 free instance hours a
# month are not burned 24/7. .git is ignored: autosave itself touches it.
keepalive() {
  [ "$KEEPALIVE" = "off" ] && return 0
  local url="${RENDER_EXTERNAL_URL:-}"
  [ -z "$url" ] && return 0
  while true; do
    sleep 300
    if [ "$KEEPALIVE" = "always" ] || pgrep -x codex >/dev/null 2>&1 || \
       [ -n "$(find "$WORKSPACE" -path '*/.git' -prune -o -path '*/node_modules' -prune -o \
               -type f -newermt '-20 minutes' -print 2>/dev/null | head -1)" ]; then
      curl -s -o /dev/null --max-time 30 "$url/" 2>/dev/null || true
    fi
  done
}
keepalive &

# ---------- 7. save everything before Render stops the container ----------
TTYD_PID=""
shutdown() {
  log "stopping: saving work"
  autosave
  mongo_backup 20
  [ -n "$TTYD_PID" ] && kill "$TTYD_PID" 2>/dev/null
  log "saved, bye"
  exit 0
}
trap shutdown TERM INT

# ---------- 8. the terminal (port opens first, checks run after) ----------
# -W is required: ttyd is read-only by default, so without it every keypress is
# dropped and the terminal looks dead.
log "codex: $(codex --version 2>&1 | head -1)  node: $(node --version)  user: $(id -un)"
log "starting terminal on :$PORT (model=$PROVIDER/$MODEL, git=$GIT_MODE, keepalive=$KEEPALIVE)"
cd "$WORKSPACE"
ttyd -W -p "$PORT" -i 0.0.0.0 -c "${TTYD_USER}:${TTYD_PASSWORD}" -t fontSize=14 \
     bash -lc 'cd "$WORKSPACE" 2>/dev/null; clear; echo "NEO-CODER ready. Type: codex   (codex -p small = lighter model)"; echo; exec bash -l' &
TTYD_PID=$!

# ---------- 9. self-test in the background: proves the agent really answers ----------
if [ "$SELFTEST" = "1" ] && { [ -n "${GROQ_API_KEY:-}" ] || [ "$PROVIDER" != "groq" ]; }; then
  (
    sleep 5
    out=$(cd /tmp && timeout 90 codex exec --skip-git-repo-check \
        "Reply with the single word READY" < /dev/null 2>&1 | tail -4 | tr '\n' ' ' | cut -c1-400)
    log "codex self-test: $out"
  ) &
fi

# Wait on ttyd; `wait` returns early on a signal so the trap can run.
while kill -0 "$TTYD_PID" 2>/dev/null; do
  wait "$TTYD_PID"
done
log "ttyd exited"
autosave
exit 1
