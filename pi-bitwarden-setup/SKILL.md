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

## Manual prerequisites (must be done in YOUR terminal first)

Three things cannot be done by an agent (no TTY / master password), and must
be done in the shell that launches the agent (so `BW_SESSION` is inherited):

1. **Log in (once, ever):** `bw login` — interactive, master password.
2. **Unlock (once per terminal session):** `bw-unlock` — exports `BW_SESSION`
   into the shell. The agent and pi inherit it; without it, the secure note
   cannot be read or created.
3. **Provide the OpenRouter key** — only needed when the secure note does not
   exist yet (or when updating it). Either run `setup.sh` in your own terminal
   so its hidden prompt reads it, or `export OPENROUTER_API_KEY=sk-or-...` in
   the shell that launches the agent. Never pass `--key` unless you accept it
   leaking into shell history / `ps`.

`preflight.sh` checks all of this read-only and tells you exactly what's left.
It is the gate the agent uses before taking over.

## Setup

First run the **read-only** preflight gate. It prints a checklist and exits 0
only when every manual prerequisite is satisfied (so `setup.sh` can finish
non-interactively):

```bash
./scripts/preflight.sh
```

- If it prints `PREFLIGHT: FAIL`, do the listed manual steps in your terminal,
  then re-run `preflight.sh`.
- Once it prints `PREFLIGHT: PASS`, apply the configuration:

```bash
./scripts/setup.sh
```

`setup.sh` is fault-tolerant and resumable: it does all vault-INDEPENDENT file
work first (helper install, rc wiring, `auth.json` merge), then the
vault-dependent secure-note step. If the vault isn't usable in the shell, the
note step is DEFERRED with a clear resume instruction and Phase A still
completes — re-running after `bw-unlock` finishes it. Nothing is left
half-configured. Re-running after a skill update adopts the new asset versions
without clobbering your vault note (use `--update-note` to replace the stored
key).

The OpenRouter key (when the note must be created) is taken from, in order:
`--key <KEY>`, the `OPENROUTER_API_KEY` env var, or an interactive prompt
(`read -s`, input hidden). **Prefer the prompt or env var** — `--key` leaks
into shell history / `ps`.

Flags (`preflight.sh` shares `--key`, `--item-name`, `--rc-file`,
`--update-note` so its key-availability check is accurate):

```
--key <KEY>          Provide the OpenRouter key (avoid; see above).
--item-name <NAME>   Bitwarden note name (default: $BW_OPENROUTER_ITEM or
                     "Pi - Openrouter API Key").
--rc-file <PATH>     Target rc file (default: ~/.zshrc, or ~/.bashrc if $SHELL is bash).
--update-note        Replace the stored key in the existing secure note.
--no-verify          (setup.sh) Skip the end-of-run resolution check.
```

## Verify

```bash
./scripts/verify.sh
```

Checks `bw` is installed, the helper is installed and sourced, `auth.json` has
the `!command`, the vault is unlocked, and the key actually resolves (masked) —
exactly the path pi uses (`execSync` of the `!`-stripped command).

(`preflight.sh` is the read-only "is setup ready to run / did it finish?"
check; `verify.sh` is the post-setup "does it actually resolve?" check.)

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

**Gate on preflight before taking over.** This is the core rule, baked in so
the agent never runs into a half-done state:

1. Run `./scripts/preflight.sh` first (read-only, safe any time).
2. If it prints `PREFLIGHT: FAIL`, **stop**. Present the enumerated manual
   steps to the user verbatim and ask them to perform them in their own
   terminal (the one that launches the agent, so `BW_SESSION` is inherited).
   Do NOT run `setup.sh` yet. Have the user re-run `preflight.sh` (or you
   re-run it once they confirm) until it PASSes.
3. Only once preflight prints `PREFLIGHT: PASS`, run `./scripts/setup.sh` — it
   will complete non-interactively (creating the note from
   `$OPENROUTER_API_KEY` if needed) and self-verify.
4. Run `./scripts/verify.sh` to confirm end-to-end resolution. Paste the user
   the masked `key resolves to: ...` line.

Why the gate exists: `setup.sh`'s only vault-dependent step is creating the
secure note, which needs the vault unlocked AND `BW_SESSION` inherited into the
agent's environment AND the key available without a TTY prompt. preflight
detects all three; without them the agent cannot finish. (If the user can't get
`BW_SESSION` into the agent env, the correct fallback is for the USER to run
`setup.sh` themselves in their terminal, where `bw-unlock` + the hidden prompt
work — tell them so.)

Fault-tolerance guarantees (so you can act confidently):
- `setup.sh` completes Phase A (helper, rc, `auth.json`) even when the vault is
  locked — it defers only the note step with a clear resume message. So a
  preflight-misjudged run still leaves files correct, never half-written.
- Before overwriting `auth.json`, if the existing `openrouter.key` is a literal
  key (not a `!command`), it's backed up to `auth.json.bak.pre-bw`.
- `setup.sh` is resumable/idempotent: re-running after a fix completes the
  remainder; re-running after a skill update adopts new asset versions without
  touching the vault note (use `--update-note` to replace the stored key).
- The `auth.json` merge is additive: re-running after a future `/login` for
  another provider keeps that provider intact; only `openrouter` is rewritten.

Other notes:
- This skill never logs keys. Prefer the user running `setup.sh` in their own
  terminal so the API key is entered via the hidden prompt and never passes
  through the model. If you run it from the agent, have the user
  `export OPENROUTER_API_KEY=...` first (the var is inherited).
- `setup.sh` / `preflight.sh` resolve their own directory through symlinks, so
  they work whether invoked from the skills repo directly or from a symlinked
  `~/.pi/agent/skills/pi-bitwarden-setup`.
