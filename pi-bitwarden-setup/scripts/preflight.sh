#!/usr/bin/env bash
# preflight.sh — read-only gate. Reports current state and any MANUAL steps
# that must be performed in the user's own terminal before setup.sh can run
# to completion non-interactively (e.g. from an agent with no TTY).
#
# Why this exists: setup.sh's vault-dependent step (creating the Bitwarden
# secure note) needs (a) the vault unlocked AND (b) BW_SESSION exported in the
# shell that launches the agent (so it is inherited), AND (c) the OpenRouter
# key available without an interactive prompt. If any of those are missing,
# setup.sh cannot finish on its own. This script detects exactly that and tells
# the user what to do — so an agent never takes over into a half-done run.
#
# Exit codes:
#   0  PASS — every manual prerequisite is satisfied; setup.sh will complete
#             non-interactively (note created/updated if needed). The agent
#             may proceed to run setup.sh.
#   1  FAIL — one or more manual steps remain; instructions printed above. Do
#             NOT run setup.sh from the agent yet — either ask the user to do
#             the manual steps and re-run preflight, or ask the user to run
#             setup.sh themselves in their own terminal.
#
# Read-only: changes nothing on disk or in the vault. Safe to run any time.

set -uo pipefail

# --- resolve skill dir (works through symlinks) ---
SELF="${BASH_SOURCE[0]}"
command -v readlink >/dev/null 2>&1 && readlink -f "$SELF" >/dev/null 2>&1 && SELF="$(readlink -f "$SELF")"
SCRIPT_DIR="$(cd "$(dirname "$SELF")" && pwd -P)"

ITEM_NAME="${BW_OPENROUTER_ITEM:-Pi - Openrouter API Key}"
KEY=""
UPDATE_NOTE=0
RC_FILE=""

usage() { sed -n '3,38p' "${BASH_SOURCE[0]}"; exit "${1:-0}"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --key) KEY="${2:?--key needs a value}"; shift 2;;
    --item-name) ITEM_NAME="${2:?--item-name needs a value}"; shift 2;;
    --rc-file) RC_FILE="${2:?--rc-file needs a value}"; shift 2;;
    --update-note) UPDATE_NOTE=1; shift;;
    -h|--help) usage 0;;
    *) echo "preflight.sh: unknown flag: $1" >&2; usage 2 >&2;;
  esac
done
[ -n "$RC_FILE" ] || RC_FILE="$HOME/.zshrc"

: "${PI_AGENT_DIR:=$HOME/.pi/agent}"
: "${PI_BITWARDEN_SH:=$HOME/.pi-bitwarden.sh}"
AUTH_FILE="$PI_AGENT_DIR/auth.json"

ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
info() { printf '  · %s\n' "$*"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$*"; }

manual=()
add_manual() { manual+=("$1"); }

echo "preflight: pi Bitwarden key resolution (read-only state check)"

# --- bw CLI ---
if command -v bw >/dev/null 2>&1; then
  ok "bw on PATH ($(bw --version 2>/dev/null || echo '?'))"
else
  if command -v npm >/dev/null 2>&1; then
    info "bw not on PATH — setup.sh will auto-install @bitwarden/cli via npm"
  else
    bad "bw not on PATH and npm unavailable"
    add_manual "Install the Bitwarden CLI manually (https://bitwarden.com/help/cli/)"
  fi
fi

# --- login / lock state ---
status="$(bw status 2>/dev/null | grep -o '"status":"[^"]*"' | head -1 | sed 's/.*:"//; s/"$//')"
[ -n "$status" ] || status=unknown
case "$status" in
  unlocked) ok "bw logged in (user: $(bw status 2>/dev/null | grep -o '"userEmail":"[^"]*"' | sed 's/.*:"//; s/"$//'))";;
  locked)   bad "vault locked"; add_manual "Run in your terminal: bw-unlock   (exports BW_SESSION for the shell that launches the agent/pi)";;
  unauthenticated) bad "not logged in to Bitwarden"; add_manual "Run in your terminal: bw login   (needs master password; interactive)";;
  *) bad "vault not reachable (status: $status)"; add_manual "Check Bitwarden CLI / network";;
esac

# --- session inheritance (only meaningful if unlocked) ---
session_in_env=0
[ -n "${BW_SESSION:-}" ] && session_in_env=1
if [ "$status" = "unlocked" ]; then
  if [ "$session_in_env" -eq 1 ]; then
    ok "BW_SESSION is set in this environment (inherited from bw-unlock)"
  else
    bad "BW_SESSION is NOT set in this environment"
    add_manual "Run bw-unlock in the shell that launches the agent, so BW_SESSION is inherited. (Without it, the agent cannot create/read the secure note.)"
  fi
fi

# --- note existence (only if session usable) ---
note_exists=0
if [ "$status" = "unlocked" ] && [ "$session_in_env" -eq 1 ]; then
  if bw get notes "$ITEM_NAME" >/dev/null 2>&1; then
    note_exists=1
    ok "secure note \"$ITEM_NAME\" exists in the vault"
  else
    info "secure note \"$ITEM_NAME\" not found — setup.sh will create it"
  fi
fi

# --- key availability (needed if note missing OR --update-note) ---
# Only assess this when the session is usable; otherwise the note's existence
# is unknown and the unlock step is the real blocker (re-evaluated after unlock).
session_usable=0
[ "$status" = "unlocked" ] && [ "$session_in_env" -eq 1 ] && session_usable=1
need_key=0
if [ "$session_usable" -eq 1 ]; then
  if [ "$UPDATE_NOTE" -eq 1 ]; then
    need_key=1
    info "--update-note: key required to replace the note body"
  elif [ "$note_exists" -eq 0 ]; then
    need_key=1
  fi
fi

key_available=0
if [ "$session_usable" -eq 1 ]; then
  if [ "$need_key" -eq 1 ]; then
    if [ -n "$KEY" ]; then
      ok "key supplied via --key (avoid; leaks into history/ps)"
      key_available=1
    elif [ -n "${OPENROUTER_API_KEY:-}" ]; then
      ok "key available via \$OPENROUTER_API_KEY (len ${#OPENROUTER_API_KEY})"
      key_available=1
    elif [ -t 0 ]; then
      info "key can be entered via setup.sh's hidden interactive prompt (TTY present)"
      key_available=1
    else
      bad "no key available non-interactively (no --key, no \$OPENROUTER_API_KEY, no TTY)"
      add_manual "Provide the OpenRouter key: run setup.sh in your own terminal (hidden prompt), OR export OPENROUTER_API_KEY=sk-or-... in the shell that launches the agent."
    fi
  else
    ok "no key needed (note already holds it)"
  fi
else
  info "key need undetermined until the vault is unlocked"
fi

# --- file-step state (visibility only; never a manual blocker) ---
[ -f "$PI_BITWARDEN_SH" ] && ok "$PI_BITWARDEN_SH installed" || info "$PI_BITWARDEN_SH not yet installed (setup.sh will add it)"
rc_hit=0
if [ -f "$RC_FILE" ] && grep -qF '.pi-bitwarden.sh' "$RC_FILE"; then rc_hit=1; ok "$RC_FILE sources .pi-bitwarden.sh"; else info "$RC_FILE does not yet source .pi-bitwarden.sh (setup.sh will add it)"; fi
if [ -f "$AUTH_FILE" ]; then
  if node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const k=j.openrouter&&j.openrouter.key;process.exit(typeof k==="string"&&k.startsWith("!")?0:1)' "$AUTH_FILE" 2>/dev/null; then
    ok "$AUTH_FILE openrouter.key is a !command"
  else
    info "$AUTH_FILE openrouter.key is NOT a !command (literal key or missing — setup.sh will fix)"
  fi
else
  info "$AUTH_FILE not present (setup.sh will create it)"
fi

# --- verdict ---
echo
if [ "${#manual[@]}" -gt 0 ]; then
  printf '  \033[31mPREFLIGHT: FAIL\033[0m — %d manual step(s) remain:\n' "${#manual[@]}"
  i=0; for m in "${manual[@]}"; do i=$((i+1)); printf '    %d. %s\n' "$i" "$m"; done
  echo
  echo "  Perform the manual step(s) in your own terminal, then re-run:"
  echo "    $SCRIPT_DIR/preflight.sh"
  echo "  Once preflight PASSes, the agent can run setup.sh to completion."
  exit 1
fi

printf '  \033[32mPREFLIGHT: PASS\033[0m — all manual prerequisites satisfied.\n'
echo "  setup.sh will complete non-interactively. To apply:"
echo "    $SCRIPT_DIR/setup.sh"
exit 0
