#!/usr/bin/env bash
# NEO-CODER startup: config -> clone -> restore -> autosave -> terminal.
# Signed: NABIL (NEO)
set -uo pipefail

PORT="${PORT:-10000}"
WORKSPACE="${WORKSPACE:-/home/node/work}"
CODEX_HOME="${CODEX_HOME:-/home/node/.codex}"
TTYD_USER="${TTYD_USER:-coder}"
[ -n "${MODEL:-}" ] && [ "$MODEL" != "openai/gpt-oss-120b" ] && MODEL_SET_BY_USER=1
MODEL="${MODEL:-openai/gpt-oss-120b}"
MODEL_SMALL="${MODEL_SMALL:-openai/gpt-oss-20b}"
PROVIDER="${PROVIDER:-auto}"          # auto | freellmapi | groq | custom
KEEPALIVE="${KEEPALIVE:-auto}"        # auto | always | off
AUTOSAVE_INTERVAL="${AUTOSAVE_INTERVAL:-300}"
SELFTEST="${SELFTEST:-1}"             # 1 = background check after the terminal is up
export WORKSPACE CODEX_HOME
# The local FreeLLMAPI must never be reached through an outbound proxy.
export NO_PROXY="127.0.0.1,localhost${NO_PROXY:+,$NO_PROXY}" no_proxy="127.0.0.1,localhost${no_proxy:+,$no_proxy}"

log() { printf '[neo-coder] %s\n' "$*"; }

# ---------- 0. validate config; refuse to expose a full-access agent weakly ----------
# The terminal is public and the agent has full access to every env var, so a
# missing or short password is fatal. TTYD_ALLOW_WEAK_PASSWORD=1 is a migration
# escape hatch only; remove it once a strong password is set.
if [ -z "${TTYD_PASSWORD:-}" ]; then
  log "FATAL: TTYD_PASSWORD is not set. The terminal is public and the agent has full access."
  log "Set TTYD_PASSWORD in Render -> Environment, then redeploy."
  exit 1
fi
if [ "${#TTYD_PASSWORD}" -lt 12 ] && [ "${TTYD_ALLOW_WEAK_PASSWORD:-0}" != "1" ]; then
  log "FATAL: TTYD_PASSWORD is shorter than 12 characters. Use a long random password."
  log "Set a stronger TTYD_PASSWORD in Render -> Environment, then redeploy."
  exit 1
fi
case "$TTYD_USER" in
  *[!A-Za-z0-9._-]*|"") log "FATAL: TTYD_USER must contain only letters, digits, dot, dash or underscore."; exit 1 ;;
esac
case "$PROVIDER" in
  auto|freellmapi|groq|custom) ;;
  *) log "FATAL: PROVIDER must be auto, freellmapi, groq or custom (got: $PROVIDER)."; exit 1 ;;
esac
case "$KEEPALIVE" in
  auto|always|off) ;;
  *) log "FATAL: KEEPALIVE must be auto, always or off (got: $KEEPALIVE)."; exit 1 ;;
esac
for v in FREELLMAPI SELFTEST; do
  case "${!v:-1}" in
    0|1) ;;
    *) log "FATAL: $v must be 0 or 1 (got: ${!v})."; exit 1 ;;
  esac
done
is_uint() { case "$1" in *[!0-9]*|"") return 1 ;; *) return 0 ;; esac; }
if ! is_uint "$AUTOSAVE_INTERVAL" || [ "$AUTOSAVE_INTERVAL" -lt 60 ]; then
  log "FATAL: AUTOSAVE_INTERVAL must be an integer >= 60 seconds (got: $AUTOSAVE_INTERVAL)."
  exit 1
fi
TTYD_MAX_CLIENTS="${TTYD_MAX_CLIENTS:-2}"
if ! is_uint "$TTYD_MAX_CLIENTS" || [ "$TTYD_MAX_CLIENTS" -lt 1 ] || [ "$TTYD_MAX_CLIENTS" -gt 10 ]; then
  log "FATAL: TTYD_MAX_CLIENTS must be an integer between 1 and 10 (got: $TTYD_MAX_CLIENTS)."
  exit 1
fi
AUTOSAVE_MAX_FILE_MB="${AUTOSAVE_MAX_FILE_MB:-10}"
if ! is_uint "$AUTOSAVE_MAX_FILE_MB" || [ "$AUTOSAVE_MAX_FILE_MB" -lt 1 ]; then
  log "FATAL: AUTOSAVE_MAX_FILE_MB must be a positive integer (got: $AUTOSAVE_MAX_FILE_MB)."
  exit 1
fi
if [ -n "${GITHUB_REPO:-}" ]; then
  case "$GITHUB_REPO" in
    */*/*|/*|*/|*" "*|*:*) log "FATAL: GITHUB_REPO must look like owner/repo (got: $GITHUB_REPO)."; exit 1 ;;
    */*) ;;
    *) log "FATAL: GITHUB_REPO must look like owner/repo (got: $GITHUB_REPO)."; exit 1 ;;
  esac
fi

mkdir -p "$CODEX_HOME" "$WORKSPACE"

# ---------- 1. FreeLLMAPI: many free APIs, one endpoint, automatic failover ----------
# Runs inside this container on 127.0.0.1:3001 (never public). Provider keys
# come from env vars and are re-applied on every boot (declarative config), so
# a wiped disk never loses them. When one free tier is rate-limited or down,
# its router moves to the next provider.
FREELLMAPI="${FREELLMAPI:-1}"           # 1 = run it, 0 = Groq direct only
FL_PORT=3001
FL_APP="${FL_APP:-/app}"
FL_DIR="$(dirname "${FREEAPI_DB_PATH:-/home/node/.freellmapi/freeapi.db}")"
FL_KEYFILE="$HOME/.freellmapi-key"
mkdir -p "$FL_DIR"

fl_config() {
  # env var -> FreeLLMAPI platform id. Empty vars are skipped.
  python3 - <<'PY'
import json, os
m = {
  "GROQ_API_KEY": "groq", "GEMINI_API_KEY": "google", "OPENROUTER_API_KEY": "openrouter",
  "CEREBRAS_API_KEY": "cerebras", "MISTRAL_API_KEY": "mistral", "NVIDIA_API_KEY": "nvidia",
  "SAMBANOVA_API_KEY": "sambanova", "HF_TOKEN": "huggingface", "COHERE_API_KEY": "cohere",
  "ZHIPU_API_KEY": "zhipu",
}
keys = [{"platform": p, "key": os.environ[e].strip(), "label": "neo-coder"}
        for e, p in m.items() if os.environ.get(e, "").strip()]
if os.environ.get("FREELLMAPI_KEYLESS", "1") == "1":
    # Anonymous free gateways: work with no key at all (last-resort fallback).
    keys += [{"platform": "kilo", "label": "keyless"}, {"platform": "ovh", "label": "keyless"}]
cfg = {"keys": keys, "routing": {"strategy": os.environ.get("FREELLMAPI_STRATEGY", "balanced")}}
extra = os.environ.get("FREELLMAPI_CONFIG_EXTRA", "").strip()
if extra:
    cfg.update(json.loads(extra))
print(json.dumps(cfg))
PY
}

fl_start() {
  ( cd "$FL_APP" && exec env PORT=$FL_PORT HOST=127.0.0.1 \
      ENCRYPTION_KEY="$FREELLMAPI_ENCRYPTION_KEY" FREEAPI_CONFIG_JSON="$FL_CONFIG" \
      NODE_OPTIONS="--max-old-space-size=${FREELLMAPI_HEAP_MB:-192}" \
      node server/dist/index.js >>/tmp/freellmapi.log 2>&1 )
}

fl_read_key() {
  # The unified key lives in FreeLLMAPI's SQLite settings table.
  ( cd "$FL_APP/server" && node --input-type=module -e "
    import { createRequire } from 'node:module';
    const Database = createRequire(process.cwd() + '/package.json')('better-sqlite3');
    const db = new Database(process.argv[1], { readonly: true, fileMustExist: true });
    const r = db.prepare(\"SELECT value FROM settings WHERE key='unified_api_key'\").get();
    if (r) process.stdout.write(r.value);
  " "$FREEAPI_DB_PATH" 2>/dev/null )
}

if [ "$FREELLMAPI" = "1" ]; then
  if [ -z "${FREELLMAPI_ENCRYPTION_KEY:-}" ]; then
    # Stable key matters: the DB (and its Mongo backup) is encrypted with it.
    FREELLMAPI_ENCRYPTION_KEY="$(printf '%s' "neo-coder:${TTYD_PASSWORD}" | sha256sum | cut -c1-64)"
    log "FREELLMAPI_ENCRYPTION_KEY not set; derived one from TTYD_PASSWORD (set your own in Render)"
  fi
  export FREELLMAPI_ENCRYPTION_KEY
fi

# ---------- 1a. model provider config ----------
# PROVIDER=auto: FreeLLMAPI when it runs, otherwise Groq direct.
# Profiles: `codex -p groq` (Groq direct) and `codex -p small` (lighter model)
# stay available as manual escape hatches.
if [ "$PROVIDER" = "auto" ]; then
  if [ "$FREELLMAPI" = "1" ]; then PROVIDER=freellmapi; else PROVIDER=groq; fi
fi
if [ "$PROVIDER" = "freellmapi" ] && [ -z "${MODEL_SET_BY_USER:-}" ] && [ "$MODEL" = "openai/gpt-oss-120b" ]; then
  MODEL="${FREELLMAPI_MODEL:-auto}"    # router picks the best healthy free model
fi
{
cat <<CFG
model = "$MODEL"
model_provider = "$PROVIDER"
approval_policy = "never"
sandbox_mode = "danger-full-access"
model_context_window = ${MODEL_CONTEXT_WINDOW:-131072}

[model_providers.freellmapi]
name = "FreeLLMAPI (free providers, auto failover)"
base_url = "http://127.0.0.1:$FL_PORT/v1"
env_key = "FREELLMAPI_KEY"
wire_api = "responses"
request_max_retries = 8
stream_max_retries = 8
stream_idle_timeout_ms = 300000

[model_providers.groq]
# Last resort only: Groq's Responses beta rejects fields Codex always sends
# (include, reasoning.summary, client_metadata). Groq keys normally go
# through FreeLLMAPI, which translates Responses -> chat.
name = "Groq (direct, Responses beta - limited with Codex)"
base_url = "https://api.groq.com/openai/v1"
env_key = "GROQ_API_KEY"
wire_api = "responses"

# Pin a model through FreeLLMAPI instead of letting the router pick.
[profiles.big]
model = "openai/gpt-oss-120b"
model_provider = "freellmapi"

[profiles.small]
model = "$MODEL_SMALL"
model_provider = "freellmapi"

[profiles.groq]
model = "openai/gpt-oss-120b"
model_provider = "groq"
CFG
if [ -n "${CUSTOM_BASE_URL:-}" ]; then
cat <<CFG

[model_providers.custom]
name = "Custom (Responses API)"
base_url = "$CUSTOM_BASE_URL"
env_key = "CUSTOM_API_KEY"
wire_api = "responses"

[profiles.custom]
model = "${CUSTOM_MODEL:-$MODEL}"
model_provider = "custom"
CFG
fi
} > "$CODEX_HOME/config.toml"

if [ "$PROVIDER" = "custom" ] && [ -z "${CUSTOM_BASE_URL:-}" ]; then
  log "WARNING: PROVIDER=custom but CUSTOM_BASE_URL is empty; codex will fail."
fi

# ---------- 1b. does Groq answer? (fast, no tokens spent) ----------
if [ -n "${GROQ_API_KEY:-}" ]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 \
    -H "Authorization: Bearer ${GROQ_API_KEY}" https://api.groq.com/openai/v1/models)
  log "groq models endpoint: HTTP $code"
elif [ "$PROVIDER" = "groq" ]; then
  log "WARNING: GROQ_API_KEY is not set; codex cannot talk to a model."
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
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    GIT_MODE=sync
  else
    GIT_MODE="readonly"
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

# ---------- 4b. start FreeLLMAPI with a watchdog ----------
if [ "$FREELLMAPI" = "1" ]; then
  FL_CONFIG="$(fl_config)" || { log "bad FREELLMAPI_CONFIG_EXTRA JSON"; FL_CONFIG='{"keys":[]}'; }
  nkeys=$(printf '%s' "$FL_CONFIG" | jq '.keys | length')
  log "freellmapi: starting with $nkeys provider entries"
  # Watchdog with backoff: 5s, 10s, ... up to 120s between restarts.
  # Circuit breaker: after 10 consecutive short-lived runs it stops
  # restarting (a crash loop would just burn the 512 MB RAM) and, when a
  # Groq key exists, points Codex at Groq direct so the agent keeps working.
  ( [ -d "$FL_APP/server/dist" ] || { log "freellmapi not installed in this image"; exit 0; }
    wait_s=5; crashes=0
    while true; do
      t0=$(date +%s); fl_start
      uptime_s=$(( $(date +%s) - t0 ))
      if [ "$uptime_s" -gt 300 ]; then wait_s=5; crashes=0; else crashes=$((crashes + 1)); fi
      if [ "$crashes" -ge 10 ]; then
        log "freellmapi crashed $crashes times in a row; giving up (see /tmp/freellmapi.log)"
        if [ -n "${GROQ_API_KEY:-}" ]; then
          sed -i '1,4{s/^model_provider = "freellmapi"/model_provider = "groq"/; s/^model = "auto"/model = "openai\/gpt-oss-120b"/}' "$CODEX_HOME/config.toml"
          log "codex config switched to Groq direct; restart the codex session to pick it up"
        fi
        exit 0
      fi
      log "freellmapi exited after ${uptime_s}s; restarting in ${wait_s}s (see /tmp/freellmapi.log)"
      sleep "$wait_s"; wait_s=$(( wait_s * 2 > 120 ? 120 : wait_s * 2 ))
    done ) &
  for _ in $(seq 1 "${FREELLMAPI_WAIT:-90}"); do
    curl -fs -o /dev/null --max-time 2 "http://127.0.0.1:$FL_PORT/api/ping" && break
    sleep 1
  done
  FREELLMAPI_KEY="$(fl_read_key)"
  if [ -n "$FREELLMAPI_KEY" ]; then
    printf '%s' "$FREELLMAPI_KEY" > "$FL_KEYFILE"; chmod 600 "$FL_KEYFILE"
    export FREELLMAPI_KEY
    log "freellmapi: ready on 127.0.0.1:$FL_PORT"
  else
    log "WARNING: freellmapi did not come up; falling back to Groq direct (limited: Groq Responses beta rejects some Codex fields)"
    sed -i '1,4{s/^model_provider = "freellmapi"/model_provider = "groq"/; s/^model = "auto"/model = "openai\/gpt-oss-120b"/}' "$CODEX_HOME/config.toml"
  fi
fi

# ---------- 5. save helpers ----------
LOCK=/tmp/neo-save.lock
autosave() {
  [ "$GIT_MODE" = "sync" ] && [ -d "$WORKSPACE/.git" ] || return 0
  (
    flock -w 60 9 || exit 0
    # Never autosave on top of an unfinished merge/rebase or with conflicts:
    # committing conflict markers unattended is worse than not saving.
    gitdir="$(git -C "$WORKSPACE" rev-parse --absolute-git-dir 2>/dev/null)"
    if [ -e "$gitdir/MERGE_HEAD" ] || [ -d "$gitdir/rebase-merge" ] || \
       [ -d "$gitdir/rebase-apply" ] || \
       [ -n "$(git -C "$WORKSPACE" diff --name-only --diff-filter=U)" ]; then
      log "autosave skipped: merge/rebase in progress or unresolved conflicts in $WORKSPACE"
      exit 0
    fi
    if [ -n "$(git -C "$WORKSPACE" status --porcelain)" ]; then
      git -C "$WORKSPACE" add -A
      # Unstage things that must never be pushed by an unattended autosave,
      # even if the workspace repo has no .gitignore of its own.
      git -C "$WORKSPACE" reset -q -- \
        ':(glob)**/.env' ':(glob)**/.env.*' ':(glob)**/node_modules/**' \
        ':(glob)**/*.pem' ':(glob)**/*.key' ':(glob)**/id_rsa*' \
        ':(glob)**/id_ed25519*' 2>/dev/null || true
      # .env.example-style templates are safe and useful to keep. Added one
      # pattern at a time: git add fails entirely if any pathspec matches
      # nothing, which would silently drop the templates that do exist.
      for pat in ':(glob)**/.env.example' ':(glob)**/.env.sample' ':(glob)**/.env.template'; do
        git -C "$WORKSPACE" add -- "$pat" 2>/dev/null || true
      done
      # Unstage oversized files (build artifacts, datasets, binaries).
      max_bytes=$((AUTOSAVE_MAX_FILE_MB * 1024 * 1024))
      git -C "$WORKSPACE" diff --cached --name-only -z |
      while IFS= read -r -d '' f; do
        size=$(stat -c%s "$WORKSPACE/$f" 2>/dev/null || echo 0)
        if [ "$size" -gt "$max_bytes" ]; then
          log "autosave: not pushing oversized file $f (${size} bytes > ${AUTOSAVE_MAX_FILE_MB} MB)"
          git -C "$WORKSPACE" reset -q -- "$f" 2>/dev/null || true
        fi
      done
      # Last line of defence: refuse to push anything that looks like a
      # credential. Patterns are split so this script does not match itself
      # when the workspace happens to be this repository.
      secret_re='gh''p_[A-Za-z0-9]{20,}|github''_pat_[A-Za-z0-9_]{20,}|AK''IA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE'' KEY-----|sk''-[A-Za-z0-9]{32,}'
      if git -C "$WORKSPACE" diff --cached -U0 | grep -Eq "^\+.*($secret_re)"; then
        log "autosave BLOCKED: staged changes look like they contain a credential; nothing was committed or pushed. Remove the secret, then save manually."
        git -C "$WORKSPACE" reset -q
        exit 0
      fi
      git -C "$WORKSPACE" diff --cached --quiet || \
        git -C "$WORKSPACE" commit -q -m "autosave $(date -u +%Y-%m-%dT%H:%M:%SZ)" || true
    fi
    if [ -n "$(git -C "$WORKSPACE" log '@{u}..' --oneline 2>/dev/null)" ] || \
       ! git -C "$WORKSPACE" rev-parse '@{u}' >/dev/null 2>&1; then
      git -C "$WORKSPACE" push -q origin HEAD 2>/dev/null || {
        if git -C "$WORKSPACE" pull -q --autostash; then
          git -C "$WORKSPACE" push -q origin HEAD || log "push failed after pull; will retry next autosave"
        else
          # Restore a clean tree instead of leaving conflict markers behind.
          git -C "$WORKSPACE" merge --abort 2>/dev/null || true
          git -C "$WORKSPACE" rebase --abort 2>/dev/null || true
          log "push failed and pull conflicted; aborted the merge, local commits are kept and will retry next autosave"
        fi
      }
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
log "starting terminal on :$PORT (provider=$(sed -n 's/^model_provider = "\(.*\)"/\1/p' "$CODEX_HOME/config.toml" | head -1), git=$GIT_MODE, keepalive=$KEEPALIVE)"
cd "$WORKSPACE" || exit 1
ttyd -W -p "$PORT" -i 0.0.0.0 -m "$TTYD_MAX_CLIENTS" -c "${TTYD_USER}:${TTYD_PASSWORD}" -t fontSize=14 \
     bash -lc '[ -f ~/.freellmapi-key ] && export FREELLMAPI_KEY="$(cat ~/.freellmapi-key)"; cd "$WORKSPACE" 2>/dev/null; clear; echo "NEO-CODER ready. Type: codex"; echo "  codex -p big = gpt-oss-120b   codex -p small = gpt-oss-20b   (default: auto failover)"; echo; exec bash -l' &
TTYD_PID=$!

# ---------- 9. self-test in the background: proves the agent really answers ----------
if [ "$SELFTEST" = "1" ]; then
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
