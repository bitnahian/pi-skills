#!/usr/bin/env bash
# verify.sh — check that the Bitwarden-backed OpenRouter key resolves the way
# pi will resolve it (via the !command in ~/.pi/agent/auth.json), plus sanity
# checks on the installed pieces. Run after setup.sh, ideally with the vault
# unlocked (`bw-unlock`).

set -euo pipefail

: "${PI_AGENT_DIR:=$HOME/.pi/agent}"
: "${PI_BITWARDEN_SH:=$HOME/.pi-bitwarden.sh}"
AUTH_FILE="$PI_AGENT_DIR/auth.json"
fail=0
ok() { printf '  \033[32m✓\033[0m %s\n' "$*"; }
bad() { printf '  \033[31m✗\033[0m %s\n' "$*"; fail=1; }

echo "verify: pi Bitwarden key resolution"

# bw present?
if command -v bw >/dev/null 2>&1; then ok "bw on PATH ($(bw --version 2>/dev/null))"; else bad "bw not on PATH (npm i -g @bitwarden/cli)"; fi

# helper installed?
[ -f "$PI_BITWARDEN_SH" ] && ok "$PI_BITWARDEN_SH present" || bad "$PI_BITWARDEN_SH missing (run setup.sh)"

# rc file sources it?
rc_hit=0
for rc in "$HOME/.zshrc" "$HOME/.bashrc"; do
  [ -f "$rc" ] || continue
  if grep -qF '.pi-bitwarden.sh' "$rc"; then ok "$rc sources .pi-bitwarden.sh"; rc_hit=1; break; fi
done
[ "$rc_hit" -eq 1 ] || bad "no rc file sources .pi-bitwarden.sh (run setup.sh)"

# auth.json shape?
if [ -f "$AUTH_FILE" ]; then
  node -e '
    const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));
    const k=j.openrouter&&j.openrouter.key;
    if(typeof k==="string"&&k.startsWith("!")){process.exit(0);}
    process.stderr.write("openrouter.key is not a !command\n");process.exit(1);
  ' "$AUTH_FILE" && ok "$AUTH_FILE openrouter.key is a !command" || bad "$AUTH_FILE openrouter.key missing/not a !command"
else
  bad "$AUTH_FILE missing (run setup.sh)"
fi

# vault state
status="$(bw status 2>/dev/null | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{try{console.log(JSON.parse(d).status)}catch{console.log("unknown")}})')"
case "$status" in
  unlocked) ok "vault unlocked" ;;
  locked)   bad "vault locked — run: bw-unlock" ;;
  *)        bad "vault not accessible (status: $status)" ;;
esac

# resolve the key exactly as pi does
resolved=""
if [ -f "$AUTH_FILE" ]; then
  resolved="$(node -e '
const fs=require("fs");
const j=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));
const {execSync}=require("child_process");
try{process.stdout.write(execSync(j.openrouter.key.slice(1),{encoding:"utf-8",stdio:["ignore","pipe","ignore"]})||"");}
catch{process.stdout.write("");}
' "$AUTH_FILE" 2>/dev/null || true)"
fi
if [ -n "$resolved" ]; then
  mask="${resolved:0:10}...${resolved: -4}"
  ok "key resolves to: $mask"
else
  bad "key did not resolve (vault locked or note missing — run setup.sh / bw-unlock)"
fi

echo
if [ "$fail" -eq 0 ]; then
  echo "  All checks passed."
  exit 0
else
  echo "  Some checks failed (see above)."
  exit 1
fi
