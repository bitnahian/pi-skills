#!/usr/bin/env bash
# setup.sh — configure Bitwarden-backed OpenRouter key resolution for pi.
#
# Does, in order, each step skipped if already done (safe to re-run):
#   1. ensure the `bw` CLI is installed (offers to `npm i -g @bitwarden/cli`)
#   2. ensure you are logged in to Bitwarden (interactive — see below)
#   3. ensure the Secure Note holding the OpenRouter key exists (creates it;
#      key from --key / $OPENROUTER_API_KEY / interactive prompt)
#   4. install ~/.pi-bitwarden.sh (the bw-unlock/bw-lock/bw-openrouter-key helpers)
#   5. append the source line to ~/.zshrc (or ~/.bashrc) — idempotent, marked block
#   6. write/merge ~/.pi/agent/auth.json with the !bw key command (preserves
#      other providers), mode 0600
#   7. verify the key resolves (if the vault is unlocked)
#
# Secret handling:
#   - The OpenRouter key is read from --key, the OPENROUTER_API_KEY env var, or
#     an interactive prompt (read -s). It is NEVER placed on any argv; it is
#     piped through stdin to node then to `bw create item`. Prefer the prompt
#     or the env var over --key (which leaks into shell history / `ps`).
#   - `bw login` and `bw unlock` are interactive (master password) and cannot
#     be done for you; this script detects those states and tells you exactly
#     what to run.
#
# Source of truth for the key command and helpers is this skill's assets/ dir,
# so re-running setup after a skill update adopts the new versions.

set -euo pipefail

# --- resolve skill dir (works through symlinks, e.g. ~/.pi/agent/skills/...) ---
SELF="${BASH_SOURCE[0]}"
command -v readlink >/dev/null 2>&1 && readlink -f "$SELF" >/dev/null 2>&1 && SELF="$(readlink -f "$SELF")"
SCRIPT_DIR="$(cd "$(dirname "$SELF")" && pwd -P)"
SKILL_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
ASSETS="$SKILL_DIR/assets"

# --- defaults / flags ---
ITEM_NAME="${BW_OPENROUTER_ITEM:-Pi - Openrouter API Key}"
KEY=""
UPDATE_NOTE=0
NO_VERIFY=0
RC_FILE=""

usage() {
  sed -n '3,40p' "${BASH_SOURCE[0]}"
  exit "${1:-0}"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --key) KEY="${2:?--key needs a value}"; shift 2;;
    --item-name) ITEM_NAME="${2:?--item-name needs a value}"; shift 2;;
    --rc-file) RC_FILE="${2:?--rc-file needs a value}"; shift 2;;
    --update-note) UPDATE_NOTE=1; shift;;
    --no-verify) NO_VERIFY=1; shift;;
    -h|--help) usage 0;;
    *) echo "setup.sh: unknown flag: $1" >&2; usage 2 >&2;;
  esac
done

: "${PI_AGENT_DIR:=$HOME/.pi/agent}"
: "${PI_BITWARDEN_SH:=$HOME/.pi-bitwarden.sh}"
AUTH_FILE="$PI_AGENT_DIR/auth.json"
KEY_ASSET="$ASSETS/openrouter-key.txt"
HELPER_ASSET="$ASSETS/pi-bitwarden.sh"
SNIPPET_ASSET="$ASSETS/zshrc.snippet.sh"

log() { printf '  %s\n' "$*"; }
warn() { printf '  \033[33mWARN:\033[0m %s\n' "$*" >&2; }
die() { printf '  \033[31mERR:\033[0m %s\n' "$*" >&2; exit 1; }

# --- 1. bw CLI ---
if ! command -v bw >/dev/null 2>&1; then
  if command -v npm >/dev/null 2>&1; then
    log "bw not found; installing @bitwarden/cli via npm ..."
    npm install -g @bitwarden/cli
  else
    die "bw not found and npm unavailable. Install the Bitwarden CLI manually (https://bitwarden.com/help/cli/) then re-run."
  fi
fi
command -v bw >/dev/null 2>&1 || die "bw still not on PATH after install — open a new shell and re-run."
log "bw: $(command -v bw) ($(bw --version 2>/dev/null || echo '?'))"

# --- 2. login state ---
# bw status prints compact single-line JSON, e.g. {"...","status":"unlocked",...}
bw_status_value() { bw status 2>/dev/null | grep -o '"status":"[^"]*"' | head -1 | sed 's/.*:"//; s/"$//'; }
BW_STATUS="$(bw_status_value)"
[ -n "$BW_STATUS" ] || BW_STATUS=unknown
case "$BW_STATUS" in
  unauthenticated)
    cat >&2 <<EOF

  Not logged in to Bitwarden. `bw login` needs your master password and is
  interactive, so this script can't do it for you. In this terminal run:

      bw login

  then re-run:

      $0

EOF
    exit 3
    ;;
  locked|unlocked) log "bw status: $BW_STATUS" ;;
  *) die "unexpected bw status: '$BW_STATUS' (is the vault reachable?)" ;;
esac

# The note-existence check / creation needs an unlocked vault.
if [ "$BW_STATUS" = "locked" ]; then
  cat >&2 <<EOF

  Vault is locked. Unlock it for this shell (interactive, master password):

      bw-unlock        # if ~/.pi-bitwarden.sh is already sourced
      # or:
      export BW_SESSION="\$(bw unlock --raw)"

  then re-run:

      $0

EOF
  exit 3
fi

# --- 3. secure note ---
note_exists() {
  # Returns 0 if a note with ITEM_NAME exists (any body), 1 otherwise.
  bw get notes "$ITEM_NAME" >/dev/null 2>&1
}
current_note() { bw get notes "$ITEM_NAME" 2>/dev/null || true; }

resolve_key() {
  # Pick the key from --key, then OPENROUTER_API_KEY, then an interactive prompt.
  if [ -n "$KEY" ]; then
    warn "--key supplied; it may appear in shell history / ps. Prefer the prompt or OPENROUTER_API_KEY."
    return 0
  fi
  if [ -n "${OPENROUTER_API_KEY:-}" ]; then
    KEY="$OPENROUTER_API_KEY"
    log "using key from \$OPENROUTER_API_KEY"
    return 0
  fi
  if [ -t 0 ]; then
    printf 'OpenRouter API key (input hidden): ' >&2
    IFS= read -rs KEY
    echo >&2
    [ -n "$KEY" ] || { warn "empty input."; return 1; }
    return 0
  fi
  cat >&2 <<EOF

  The OpenRouter API key is needed to create the Bitwarden secure note
  "$ITEM_NAME". This terminal isn't interactive, so either:

    a) export the key and re-run:
         export OPENROUTER_API_KEY=sk-or-...
         $0
    b) run this script directly in your own terminal so it can prompt:
         $SCRIPT_DIR/setup.sh
EOF
  return 1
}

create_note() {
  # $1 = key (read via stdin to avoid argv exposure)
  local name="$ITEM_NAME"
  log "creating Bitwarden Secure Note \"$name\" ..."
  local json
  json=$(printf '%s' "$KEY" | node - "$name" <<'NODE'
let key="";process.stdin.on("data",c=>key+=c).on("end",()=>{
  process.stdout.write(JSON.stringify({type:2,name:process.argv[2],notes:key,secureNote:{type:0}}));
});
NODE
)
  printf '%s' "$json" | bw encode | bw create item >/dev/null
  log "note created."
}

if note_exists; then
  if [ "$UPDATE_NOTE" -eq 1 ]; then
    if resolve_key; then
      # Replace the note body by recreating the item (delete old by id, create new).
      local_id="$(bw get item "$ITEM_NAME" 2>/dev/null | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{try{console.log(JSON.parse(d).id)}catch{console.log("")}})')"
      [ -n "$local_id" ] && bw delete item "$local_id" >/dev/null 2>&1 && log "deleted old note (id=$local_id)."
      create_note
    else
      die "cannot update note without a key."
    fi
  else
    log "secure note \"$ITEM_NAME\" already exists (use --update-note to replace its key)."
  fi
else
  if resolve_key; then
    create_note
  else
    die "cannot create the note without the key."
  fi
fi
# Sanity: the note now resolves.
note_exists || die "note still missing after create step — check `bw sync` and retry."

# --- 4. ~/.pi-bitwarden.sh ---
install -m 644 "$HELPER_ASSET" "$PI_BITWARDEN_SH"
log "installed $PI_BITWARDEN_SH"

# --- 5. rc file (zshrc / bashrc) ---
if [ -z "$RC_FILE" ]; then
  case "${SHELL:-}" in
    *bash) RC_FILE="$HOME/.bashrc" ;;
    *)     RC_FILE="$HOME/.zshrc" ;;
  esac
fi
touch "$RC_FILE"
if grep -qF 'pi-bitwarden-setup' "$RC_FILE" || grep -qF '.pi-bitwarden.sh' "$RC_FILE"; then
  log "$RC_FILE already sources .pi-bitwarden.sh — left as is"
else
  {
    echo
    cat "$SNIPPET_ASSET"
  } >> "$RC_FILE"
  log "appended source block to $RC_FILE"
fi

# --- 6. ~/.pi/agent/auth.json (merge, preserve other providers) ---
mkdir -p "$PI_AGENT_DIR"
node - "$AUTH_FILE" "$KEY_ASSET" <<'NODE'
const fs = require("fs");
const [,, authFile, keyAsset] = process.argv;
const key = fs.readFileSync(keyAsset, "utf8").trim();
let j = {};
try { j = JSON.parse(fs.readFileSync(authFile, "utf8")); }
catch { j = {}; }
if (typeof j !== "object" || j === null) j = {};
j.openrouter = { type: "api_key", key };
fs.writeFileSync(authFile, JSON.stringify(j, null, 2) + "\n");
NODE
chmod 600 "$AUTH_FILE"
log "wrote $AUTH_FILE (openrouter key = !bw command, mode 0600)"

# --- 7. verify ---
if [ "$NO_VERIFY" -eq 1 ]; then
  log "--no-verify: skipping resolution check"
  exit 0
fi
log "verifying key resolution ..."
resolved="$(node -e '
const fs=require("fs");
const j=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));
const {execSync}=require("child_process");
try{process.stdout.write(execSync(j.openrouter.key.slice(1),{encoding:"utf-8",stdio:["ignore","pipe","ignore"]})||"");}
catch{process.stdout.write("");}
' "$AUTH_FILE" 2>/dev/null || true)"
if [ -n "$resolved" ]; then
  mask="${resolved:0:10}...${resolved: -4}"
  log "OK — key resolves to: $mask"
  cat <<EOF

  Done. Workflow on this machine:
    1. Open a terminal and run:  bw-unlock
    2. Launch pi. The OpenRouter key is fetched from Bitwarden at startup.
  If the vault is ever locked, pi falls back to \$OPENROUTER_API_KEY (if set).
  NOTE: pi caches !command results for the process lifetime — unlock the vault
  BEFORE launching pi (or restart pi after unlocking).

EOF
else
  warn "key did not resolve right now (vault locked in this non-interactive run?)."
  warn "Run `bw-unlock` in your shell, then:  $SCRIPT_DIR/verify.sh"
fi
