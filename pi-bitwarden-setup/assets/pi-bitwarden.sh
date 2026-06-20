# ~/.pi-bitwarden.sh — Bitwarden helpers for pi.
#
# pi's ~/.pi/agent/auth.json resolves the OpenRouter key by executing the
# !command:
#   bw status 2>/dev/null | grep -q '"status":"unlocked"' \
#     && bw get notes 'Pi - Openrouter API Key' \
#     || printf '%s' "$OPENROUTER_API_KEY"
# (see pi docs: auth.json "key" supports "!command" shell execution, cached
#  for the process lifetime). `bw status` is the gate because a bare `bw get`
#  on a locked vault prompts interactively for the master password instead of
#  failing — which would hang pi's non-interactive execSync and never reach the
#  `||` env-var fallback. For the command to work, the vault must be unlocked
#  in this shell, i.e. BW_SESSION must be exported. `bw-unlock` does that.
#
# Sourced from ~/.zshrc (or ~/.bashrc). Safe to source even before `bw` is
# installed: the functions simply warn if `bw` is missing.

# Name of the Bitwarden *Secure Note* whose note body holds the OpenRouter key.
export BW_OPENROUTER_ITEM="Pi - Openrouter API Key"

# Unlock the vault for this shell session and cache the session key.
# Run once per terminal before launching `pi`.
bw-unlock() {
  command -v bw >/dev/null 2>&1 || {
    echo "bw-unlock: \`bw\` not found. Install with: npm install -g @bitwarden/cli" >&2
    return 1
  }
  if [ -n "$BW_SESSION" ] && bw status --session "$BW_SESSION" 2>/dev/null | grep -q '"status":"unlocked"'; then
    echo "bw-unlock: vault already unlocked this session."
    return 0
  fi
  # NOTE: do NOT redirect stderr here — `bw unlock` prints the
  # "Master password:" prompt to stderr and reads the answer from the
  # TTY. With `2>/dev/null` the prompt vanishes and the command appears
  # to hang in a fresh terminal while silently waiting for input.
  local sess
  if ! sess=$(bw unlock --raw) || [ -z "$sess" ]; then
    echo "bw-unlock: failed (not logged in? run: bw login)" >&2
    return 1
  fi
  export BW_SESSION="$sess"
  echo "bw-unlock: vault unlocked. BW_SESSION set for this shell."
}

# Lock the vault and clear the session from this shell.
bw-lock() {
  command -v bw >/dev/null 2>&1 || return 1
  bw lock --session "$BW_SESSION" 2>/dev/null
  unset BW_SESSION
  echo "bw-lock: vault locked, BW_SESSION cleared."
}

# Print the OpenRouter key from Bitwarden (needs bw-unlock first).
# Useful for debugging the value pi will receive.
bw-openrouter-key() {
  bw get notes "$BW_OPENROUTER_ITEM" "${BW_SESSION:+--session "$BW_SESSION"}"
}
