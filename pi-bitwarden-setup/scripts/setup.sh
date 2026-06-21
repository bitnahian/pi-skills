#!/usr/bin/env bash
# setup.sh — configure Bitwarden-backed OpenRouter key resolution for pi.
#
# Fault-tolerant and resumable. Steps are ordered so that vault-INDEPENDENT
# work always completes first; the only vault-dependent step (creating /
# updating the Bitwarden secure note) is deferred gracefully when the vault
# is locked, with a clear "what's left" message. Re-running picks up where it
# left off. Nothing is left half-configured.
#
#   Phase A (vault-independent — always runs):
#     1. ensure `bw` CLI is installed (auto-install via npm if missing)
#     2. install ~/.pi-bitwarden.sh (bw-unlock/bw-lock/bw-openrouter-key)
#     3. append the source line to ~/.zshrc (or ~/.bashrc) — idempotent, marked
#     4. write/merge ~/.pi/agent/auth.json with the !bw key command
#        (preserves other providers), mode 0600
#   Phase B (vault-dependent — runs only if the vault is unlocked in this
#   shell, i.e. BW_SESSION is usable; otherwise deferred):
#     5. create / update the Bitwarden Secure Note holding the key
#   Phase C:
#     6. verify the key resolves (exactly the path pi uses), unless --no-verify
#
# Run preflight.sh first to see which manual steps (bw login, bw-unlock,
# providing the key) are still required before this script can finish
# non-interactively.
#
# Secret handling:
#   - The OpenRouter key is read from --key, OPENROUTER_API_KEY, or an
#     interactive prompt (read -s). It is NEVER placed on any argv; it is
#     piped through stdin to node then to `bw create item`. Prefer the prompt
#     or the env var over --key (which leaks into shell history / `ps`).
#   - `bw login` and `bw unlock` are interactive (master password) and cannot
#     be done for you; this script detects those states and tells you exactly
#     what to run.

set -uo pipefail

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

usage() { sed -n '3,46p' "${BASH_SOURCE[0]}"; exit "${1:-0}"; }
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

log()  { printf '  %s\n' "$*"; }
warn() { printf '  \033[33mWARN:\033[0m %s\n' "$*" >&2; }
die()  { printf '  \033[31mERR:\033[0m %s\n' "$*" >&2; exit 1; }

# ============================================================ Phase A: files
# --- 1. bw CLI ---
if ! command -v bw >/dev/null 2>&1; then
  if command -v npm >/dev/null 2>&1; then
    log "bw not found; installing @bitwarden/cli via npm ..."
    npm install -g @bitwarden/cli || die "npm install failed. Install the Bitwarden CLI manually and re-run."
  else
    die "bw not found and npm unavailable. Install the Bitwarden CLI manually (https://bitwarden.com/help/cli/) then re-run."
  fi
fi
command -v bw >/dev/null 2>&1 || die "bw still not on PATH after install — open a new shell and re-run."
log "bw: $(command -v bw) ($(bw --version 2>/dev/null || echo '?'))"

# --- 2. ~/.pi-bitwarden.sh ---
install -m 644 "$HELPER_ASSET" "$PI_BITWARDEN_SH"
log "installed $PI_BITWARDEN_SH"

# --- 3. rc file (zshrc / bashrc) ---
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
  { echo; cat "$SNIPPET_ASSET"; } >> "$RC_FILE"
  log "appended source block to $RC_FILE"
fi

# --- 4. ~/.pi/agent/auth.json (merge, preserve other providers) ---
mkdir -p "$PI_AGENT_DIR"
# Safety: if the existing openrouter.key is a literal key (not a !command),
# back it up before overwriting, so it's recoverable if anything goes wrong.
if [ -f "$AUTH_FILE" ] && ! node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const k=j.openrouter&&j.openrouter.key;process.exit(typeof k==="string"&&k.startsWith("!")?0:1)' "$AUTH_FILE" 2>/dev/null; then
  cp -p "$AUTH_FILE" "$AUTH_FILE.bak.pre-bw" 2>/dev/null && log "backed up existing literal key to $AUTH_FILE.bak.pre-bw"
fi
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

# ============================================================ Phase B: note
bw_status_value() { bw status 2>/dev/null | grep -o '"status":"[^"]*"' | head -1 | sed 's/.*:"//; s/"$//'; }
session_usable() {
  # 0 = vault unlocked AND BW_SESSION present in this shell (so bw get/create work).
  [ "$(bw_status_value)" = "unlocked" ] && [ -n "${BW_SESSION:-}" ]
}

note_exists() { bw get notes "$ITEM_NAME" >/dev/null 2>&1; }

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
  "$ITEM_NAME", but this terminal isn't interactive. Either:
    a) export the key and re-run:  export OPENROUTER_API_KEY=sk-or-...
    b) run this script in your own terminal so it can prompt:
         $SCRIPT_DIR/setup.sh
EOF
  return 1
}

create_note() {
  log "creating Bitwarden Secure Note \"$ITEM_NAME\" ..."
  local json
  json=$(printf '%s' "$KEY" | node - "$ITEM_NAME" <<'NODE'
let key="";process.stdin.on("data",c=>key+=c).on("end",()=>{
  process.stdout.write(JSON.stringify({type:2,name:process.argv[2],notes:key,secureNote:{type:0}}));
});
NODE
)
  printf '%s' "$json" | bw encode | bw create item >/dev/null
  log "note created."
}

note_phase=skipped
if session_usable; then
  if note_exists; then
    if [ "$UPDATE_NOTE" -eq 1 ]; then
      if resolve_key; then
        local_id="$(bw get item "$ITEM_NAME" 2>/dev/null | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{try{console.log(JSON.parse(d).id)}catch{console.log("")}})')"
        [ -n "$local_id" ] && bw delete item "$local_id" >/dev/null 2>&1 && log "deleted old note (id=$local_id)."
        create_note
        note_phase=updated
      else
        die "cannot update note without a key."
      fi
    else
      log "secure note \"$ITEM_NAME\" already exists (use --update-note to replace its key)."
      note_phase=exists
    fi
  else
    if resolve_key; then
      create_note
      note_phase=created
    else
      die "cannot create the note without the key."
    fi
  fi
  note_exists || die "note still missing after create step — check \`bw sync\` and retry."
else
  st="$(bw_status_value)"; [ -n "$st" ] || st=unknown
  warn "vault not usable in this shell (status: $st, BW_SESSION ${BW_SESSION:+set}${BW_SESSION:-unset})."
  warn "Phase A (files) is complete. The secure note step is DEFERRED."
  note_phase=deferred
fi

# ============================================================ Phase C: verify
if [ "$NO_VERIFY" -eq 1 ]; then
  log "--no-verify: skipping resolution check"
else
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
  else
    warn "key did not resolve right now (vault locked in this non-interactive run?)."
  fi
fi

# ============================================================ summary
echo
echo "  Summary:"
echo "    [A] files:            done  (helper, rc, auth.json)"
case "$note_phase" in
  created)  echo "    [B] secure note:      created" ;;
  updated)  echo "    [B] secure note:      updated" ;;
  exists)   echo "    [B] secure note:      already existed (unchanged)" ;;
  skipped)  echo "    [B] secure note:      n/a" ;;
  deferred) echo "    [B] secure note:      DEFERRED — see below" ;;
esac
if [ "$note_phase" = "deferred" ]; then
  cat <<EOF

  Remaining manual step (do it in your own terminal, then re-run setup):
    bw-unlock
    $SCRIPT_DIR/setup.sh $([ "$UPDATE_NOTE" -eq 1 ] && echo --update-note)
  (setup is resumable — Phase A won't be repeated needlessly; it creates the
   note on the next run once the vault is unlocked.)

EOF
else
  cat <<EOF

  Done. Workflow on this machine:
    1. Open a terminal and run:  bw-unlock
    2. Launch pi. The OpenRouter key is fetched from Bitwarden at startup.
  If the vault is ever locked, pi falls back to \$OPENROUTER_API_KEY (if set).
  NOTE: pi caches !command results for the process lifetime — unlock the vault
  BEFORE launching pi (or restart pi after unlocking).

EOF
fi
