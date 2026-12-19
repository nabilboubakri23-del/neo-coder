#!/usr/bin/env bash
# NEO-CODER startup: config -> restore -> clone -> terminal.
set -uo pipefail

PORT="${PORT:-10000}"
WORKSPACE="${WORKSPACE:-/home/coder/work}"
CODEX_HOME="${CODEX_HOME:-/home/coder/.codex}"
TTYD_USER="${TTYD_USER:-coder}"
TTYD_PASSWORD="${TTYD_PASSWORD:-changeme}"
MODEL="${MODEL:-openai/gpt-oss-120b}"
PROVIDER="${PROVIDER:-freellmapi}"
KEEPALIVE="${KEEPALIVE:-auto}"   # auto | always | off

log() { printf '[neo-coder] %s\n' "$*"; }

mkdir -p "$CODEX_HOME" "$WORKSPACE"

# ---------- 1. model provider config ----------
# Codex speaks the OpenAI wire format, so any free OpenAI-compatible API works.
cat > "$CODEX_HOME/config.toml" <<CFG
model = "$MODEL"
model_provider = "freellmapi"
approval_policy = "never"
sandbox_mode = "danger-full-access"
model_context_window = ${MODEL_CONTEXT_WINDOW:-131072}
model_max_output_tokens = ${MODEL_MAX_OUTPUT:-32768}

[model_providers.groq]
name = "Groq (direct, Responses beta - broken with Codex)"
base_url = "https://api.groq.com/openai/v1"
env_key = "GROQ_API_KEY"
wire_api = "responses"

[model_providers.freellmapi]
name = "FreeLLMAPI gateway (localhost)"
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

# ---------- 1c. FreeLLMAPI gateway ----------
# Codex only speaks the OpenAI Responses API, and Groq's beta rejects three
# fields Codex always sends (include, reasoning.summary, client_metadata).
# FreeLLMAPI implements the Responses surface and translates to the provider's
# chat API, so Codex talks to it on localhost. Its SQLite state is rebuilt from
# FREEAPI_CONFIG_JSON on every boot, so nothing here needs a disk.
# FreeLLMAPI switches on every no-key provider (Kilo, OVH, LLM7, AI Horde...) on a
# fresh database, and those log the prompts they serve. This turns that off and
# drops their sentinel rows, so a request can only ever reach his own key.
# The gateway's SQLite lives wherever its cwd puts it, so find it instead of guessing.
find_db() {
  FREEAPI_DB=$(find /app -name 'freeapi.db' -type f 2>/dev/null | head -1)
}

lock_gateway() {
  [ -n "${FREEAPI_DB:-}" ] || find_db
  [ -n "${FREEAPI_DB:-}" ] || return 0
  local out
  out=$(node -e '
    try {
      const D = require("/app/node_modules/better-sqlite3");
      const db = new D(process.argv[1]);
      db.prepare("update settings set value = ? where key = ?").run("skip", "keyless_defaults");
      const del = db.prepare("delete from api_keys where label = ?").run("");
      const rows = db.prepare("select platform from api_keys").all();
      process.stdout.write("removed " + del.changes + " keyless row(s); platforms=" + rows.map(r => r.platform).join(","));
    } catch (e) { process.stdout.write("lock failed: " + e.message); }
  ' "$FREEAPI_DB" 2>&1 | tr '\n' ' ' | cut -c1-300)
  log "gateway $out"
}

if [ -n "${GROQ_API_KEY:-}" ] && [ "${FREELMAPI:-1}" = "1" ] && [ -f /app/server/dist/index.js ]; then
  export ENCRYPTION_KEY="${ENCRYPTION_KEY:-$(node -e 'console.log(require("crypto").randomBytes(32).toString("hex"))')}"
  export FREEAPI_CONFIG_JSON="{\"admin\":{\"email\":\"neo@coder.local\",\"password\":\"$(node -e 'console.log(require("crypto").randomBytes(16).toString("hex"))')\"},\"keys\":[{\"platform\":\"groq\",\"key\":\"${GROQ_API_KEY}\"}],\"routing\":{\"strategy\":\"balanced\"}}"
  ( cd /app && HOST=127.0.0.1 PORT=3001 NODE_ENV=production node server/dist/index.js > /tmp/freellmapi.log 2>&1 & )
  for _ in $(seq 1 40); do
    curl -sf -o /dev/null -m 2 http://127.0.0.1:3001/api/health && break
    sleep 1
  done
  FREELLMAPI_KEY=""
  FREEAPI_DB=""
  for _ in $(seq 1 40); do
    find_db
    if [ -n "$FREEAPI_DB" ]; then
      FREELLMAPI_KEY=$(node -e '
    try {
      const D = require("/app/node_modules/better-sqlite3");
      const db = new D(process.argv[1], { readonly: true });
      const r = db.prepare("select value from settings where key = ?").get("unified_api_key");
      process.stdout.write(r ? r.value : "");
    } catch (e) { process.stdout.write(""); }
  ' "$FREEAPI_DB" 2>/tmp/keyerr.log)
    fi
    [ -n "$FREELLMAPI_KEY" ] && break
    sleep 1
  done
  if [ -n "$FREELLMAPI_KEY" ]; then
    export FREELLMAPI_KEY
    PROVIDER=freellmapi
    export PROVIDER
    sed -i 's/^model_provider = .*/model_provider = "freellmapi"/' "$CODEX_HOME/config.toml"
    log "freellmapi up, unified key loaded, provider=freellmapi"
    lock_gateway
  else
    log "freellmapi did not produce a key (db=$FREEAPI_DB err=$(tr '\n' ' ' < /tmp/keyerr.log 2>/dev/null | cut -c1-160)): $(tail -2 /tmp/freellmapi.log | tr '\n' ' ')"
  fi
  lock_gateway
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
  PLAIN_URL="https://github.com/${GITHUB_REPO}.git"
  AUTH_HEADER="AUTHORIZATION: Basic $(printf 'x-access-token:%s' "$GITHUB_TOKEN" | base64 | tr -d '\n')"
  if [ -d "$WORKSPACE/.git" ]; then
    # keep the token out of .git/config so nothing in the workspace can read it
    git -C "$WORKSPACE" config remote.origin.url "$PLAIN_URL"
    git -C "$WORKSPACE" -c http.extraheader="$AUTH_HEADER" pull --rebase --autostash || log "pull failed, using local copy"
  elif [ -z "$(ls -A "$WORKSPACE" 2>/dev/null)" ]; then
    git clone "$REPO_URL" "$WORKSPACE" || log "clone failed"
    [ -d "$WORKSPACE/.git" ] && git -C "$WORKSPACE" config remote.origin.url "$PLAIN_URL"
  fi
fi
# never autosave secrets or build noise
if [ -d "$WORKSPACE/.git" ]; then
  mkdir -p "$WORKSPACE/.git/info" 2>/dev/null
  cat > "$WORKSPACE/.git/info/exclude" <<'EXC'
.env
.env.*
*.env
*.pem
*.key
*.p12
*.log
logs/
node_modules/
secrets*
EXC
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
    if [ -n "${GITHUB_TOKEN:-}" ]; then
      git -C "$WORKSPACE" -c http.extraheader="AUTHORIZATION: Basic $(printf 'x-access-token:%s' "$GITHUB_TOKEN" | base64 | tr -d '\n')" push -q origin HEAD || log "push failed"
    else
      git -C "$WORKSPACE" push -q origin HEAD || log "push failed"
    fi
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
if [ -n "${GITHUB_TOKEN:-}" ]; then
  n=$(curl -s -m 15 -H "Authorization: Bearer ${GITHUB_TOKEN}" \
      "https://api.github.com/user/repos?per_page=100&affiliation=owner,collaborator,organization_member" \
      | grep -c '"full_name"' || true)
  log "github token reaches $n repo(s)"
fi
log "node: $(node --version)  user: $(id -un)  workspace: $WORKSPACE"
if [ -n "${GROQ_API_KEY:-}" ]; then
  selftest=$(cd "$WORKSPACE" && timeout 90 codex exec --skip-git-repo-check \
      "Reply with the single word READY" < /dev/null 2>&1 | tail -4 | tr '\n' ' ' | cut -c1-400)
  log "codex self-test: $selftest"
  # the catalog sync lands a few seconds after boot; lock again so nothing it
  # enabled survives
  lock_gateway
fi

# ---------- 8. the terminal ----------
# -W is required: ttyd is read-only by default, so without it every keypress is
# dropped and the terminal looks dead.
log "starting terminal on :$PORT (model=$PROVIDER/$MODEL, keepalive=$KEEPALIVE)"
cd "$WORKSPACE"
# The GitHub token stays out of the interactive shell: the agent never needs it,
# and anything running in that terminal should not be able to push.
exec env -u GITHUB_TOKEN ttyd -W -p "$PORT" -i 0.0.0.0 -c "${TTYD_USER}:${TTYD_PASSWORD}" -t fontSize=14 \
     bash -lc 'cd "$WORKSPACE" 2>/dev/null; clear; echo "NEO-CODER ready. Type: codex"; echo; exec bash -l'
