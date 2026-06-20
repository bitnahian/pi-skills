---
name: pi-bitwarden-setup
description: Set up Bitwarden-backed OpenRouter API key resolution for pi on a fresh install. Creates the Bitwarden secure note holding the key, installs the bw-unlock/bw-lock shell helpers, wires the rc file (~/.zshrc or ~/.bashrc), and writes ~/.pi/agent/auth.json with the !bw key command (with an OPENROUTER_API_KEY env-var fallback). Use when configuring pi credentials on a new machine, or repairing/migrating the Bitwarden credential setup.
---

# pi-bitwarden-setup

Configures pi so its OpenRouter API key is resolved from Bitwarden at startup
(via a `!command` in `auth.json`), instead of a literal key in a file. The vault
must be unlocked in the shell that launches pi (`bw-unlock`); if it isn't, pi
falls back to the `OPENROUTER_API_KEY` environment variable.

## How the resolution works (why the skill exists)

pi's `auth.json` `key` field accepts a `!command` (shell, stdout used as the
key, cached for the process lifetime — see pi docs: `models.md` / `auth.json`).
The key value this skill installs is:

```
!bw status 2>/dev/null | grep -q '"status":"unlocked"' && bw get notes 'Pi - Openrouter API Key' || printf '%s' "$OPENROUTER_API_KEY"
```

The `bw status` gate is essential: a bare `bw get` on a **locked** vault prompts
interactively for the master password (exit 0, empty stdout) instead of failing,
which would hang pi's non-interactive `execSync` and never reach the `||`
fallback. `bw status` is non-interactive and only reports `unlocked` when `bw
get` will actually succeed.

## Files this skill manages

| Target | Source | Notes |
|---|---|---|
| `~/.pi-bitwarden.sh` | `assets/pi-bitwarden.sh` | `bw-unlock` / `bw-lock` / `bw-openrouter-key` helpers + `BW_OPENROUTER_ITEM` |
| `~/.zshrc` (or `~/.bashrc`) | `assets/zshrc.snippet.sh` | Appended once, inside a `>>> pi-bitwarden-setup >>>` marker block |
| `~/.pi/agent/auth.json` | `assets/openrouter-key.txt` | Merged: sets `openrouter.key` to the `!bw` command, **preserves other providers** (e.g. OAuth from `/login`), mode 0600 |
| Bitwarden Secure Note | created at runtime | Name from `BW_OPENROUTER_ITEM` (default `Pi - Openrouter API Key`); note body = the API key |

No credentials are stored in the skill repo. The key lives only in Bitwarden.

## Setup

Run the setup script. It is idempotent — re-running after a skill update adopts
the new asset versions without clobbering your vault note (use `--update-note`
to replace the stored key).

```bash
./scripts/setup.sh
```

Interactive bits the script can't do for you (master password / API key entry):

1. **`bw login`** — if not logged in, the script stops and tells you to run
   `bw login`, then re-run `setup.sh`.
2. **Unlock** — if the vault is locked, it tells you to run `bw-unlock`
   (or `export BW_SESSION="$(bw unlock --raw)"`), then re-run.
3. **The OpenRouter key** — needed only when creating the secure note. The
   script takes it from, in order: `--key <KEY>`, the `OPENROUTER_API_KEY` env
   var, or an interactive prompt (`read -s`, input hidden). **Prefer the prompt
   or env var** — `--key` leaks into shell history / `ps`. If stdin isn't a TTY
   (e.g. an agent runs the script), it asks you to `export OPENROUTER_API_KEY`
   first or run the script yourself in a real terminal.

Flags:

```
--key <KEY>          Provide the OpenRouter key (avoid; see above).
--item-name <NAME>   Bitwarden note name (default: $BW_OPENROUTER_ITEM or
                     "Pi - Openrouter API Key").
--rc-file <PATH>     Target rc file (default: ~/.zshrc, or ~/.bashrc if $SHELL is bash).
--update-note        Replace the stored key in the existing secure note.
--no-verify          Skip the end-of-run resolution check.
```

## Verify

```bash
./scripts/verify.sh
```

Checks `bw` is installed, the helper is installed and sourced, `auth.json` has
the `!command`, the vault is unlocked, and the key actually resolves (masked) —
exactly the path pi uses (`execSync` of the `!`-stripped command).

## Day-to-day usage after setup

```bash
bw-unlock     # once per terminal, exports BW_SESSION
pi            # pi fetches the key from Bitwarden at startup
```

Caveats:
- pi caches `!command` results for the **process lifetime**, and reads
  `auth.json` at startup. Unlock the vault *before* launching pi, or restart pi
  after unlocking.
- If the vault is locked when pi starts, it falls back to `$OPENROUTER_API_KEY`
  if set; otherwise key resolution throws (no silent broken state).
- For **subscription** providers (ChatGPT/Claude/Copilot), OAuth refresh tokens
  are not portable — run `/login` on each machine; this skill only handles the
  OpenRouter API-key provider.

## Agent notes

- This skill is safe to load and run; it never logs keys. Prefer running
  `setup.sh` *in the user's own terminal* so the API key is entered via the
  hidden prompt and never passes through the model. If you must run it from the
  agent, ask the user to `export OPENROUTER_API_KEY=...` in their shell first,
  then run `./scripts/setup.sh` (the var is inherited).
- `setup.sh` resolves its own directory through symlinks, so it works whether
  invoked from the skills repo directly or from a symlinked
  `~/.pi/agent/skills/pi-bitwarden-setup`.
- The auth.json merge is additive: re-running after a future `/login` for
  another provider keeps that provider intact; only `openrouter` is (re)written.
