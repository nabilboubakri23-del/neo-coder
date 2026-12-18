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
base_url = "http://127.0.0.1:3001/v1"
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

# ---------- 1c. shim: Groq's Responses beta rejects three fields Codex always sends ----------
# Codex sends include / reasoning.summary / client_metadata; Groq answers
# "Field 'include' is not supported" and "unknown field client_metadata".
# This strips them and forwards everything else, unchanged and streamed.
cat > /tmp/shim.js <<'SHIM'
const http = require('http');
const https = require('https');
const UPSTREAM = process.env.UPSTREAM || 'https://api.groq.com';
http.createServer((req, res) => {
  if (!req.url.startsWith('/v1/responses')) { res.writeHead(404); return res.end(); }
  let b = '';
  req.on('data', (c) => (b += c));
  req.on('end', () => {
    let j;
    try { j = JSON.parse(b); } catch (e) { res.writeHead(400); return res.end('{"error":"bad json"}'); }
    delete j.include;
    delete j.client_metadata;
    if (j.reasoning && typeof j.reasoning === 'object') {
      delete j.reasoning.summary;
      if (!Object.keys(j.reasoning).length) delete j.reasoning;
    }
    const body = JSON.stringify(j);
    const up = https.request(UPSTREAM + '/openai/v1/responses', {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'authorization': req.headers.authorization || '',
        'accept': 'text/event-stream',
        'content-length': Buffer.byteLength(body),
      },
    }, (r) => { res.writeHead(r.statusCode, r.headers); r.pipe(res); });
    up.on('error', (e) => { try { res.writeHead(502); res.end(String(e)); } catch (_) {} });
    up.write(body); up.end();
  });
}).listen(3001, '127.0.0.1', () => console.log('shim on 3001'));
SHIM
node /tmp/shim.js > /tmp/shim.log 2>&1 &
sleep 1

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
  probe() {
    local label="$1" body="$2"
    local out
    out=$(curl -s -m 30 -w ' HTTP:%{http_code}' https://api.groq.com/openai/v1/responses \
          -H "Authorization: Bearer ${GROQ_API_KEY}" -H "Content-Type: application/json" \
          -d "$body" | tr '\n' ' ' | cut -c1-160)
    log "probe $label:$out"
  }
  M="$MODEL"
  probe 1-minimal      "{\"model\":\"$M\",\"input\":\"READY\"}"
  probe 2-store        "{\"model\":\"$M\",\"input\":\"READY\",\"store\":false}"
  probe 3-include      "{\"model\":\"$M\",\"input\":\"READY\",\"include\":[\"reasoning.encrypted_content\"]}"
  probe 4-reasoning    "{\"model\":\"$M\",\"input\":\"READY\",\"reasoning\":{\"summary\":\"auto\"}}"
  probe 5-cachekey     "{\"model\":\"$M\",\"input\":\"READY\",\"prompt_cache_key\":\"abc\"}"
  probe 6-parallel     "{\"model\":\"$M\",\"input\":\"READY\",\"parallel_tool_calls\":true,\"tool_choice\":\"auto\"}"
  probe 7-clientmeta   "{\"model\":\"$M\",\"input\":\"READY\",\"client_metadata\":{\"a\":\"b\"}}"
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
