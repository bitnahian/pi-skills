# pi skills

Personal [pi](https://github.com/earendil-works/pi-mono) agent skills —
self-contained capability packages following the
[Agent Skills](https://agentskills.io/specification) standard.

## Skills

| Skill | Description |
|---|---|
| [`pi-bitwarden-setup`](./pi-bitwarden-setup/) | Configure Bitwarden-backed OpenRouter API key resolution for pi. Creates the Bitwarden secure note, installs `bw-unlock`/`bw-lock` shell helpers, wires the rc file, and writes `~/.pi/agent/auth.json` with a `!bw` key command (with an `OPENROUTER_API_KEY` env-var fallback). |

## Using these skills

Pi discovers skills from several locations. Easiest options:

```bash
# 1. Clone anywhere and point pi at it via settings.json "skills" array:
git clone <this-repo-url> ~/projects/skills
# then in ~/.pi/agent/settings.json add:
#   "skills": ["~/projects/skills"]

# 2. Or symlink/copy a skill into pi's global skills dir:
ln -s ~/projects/skills/pi-bitwarden-setup ~/.pi/agent/skills/pi-bitwarden-setup
```

Each skill has its own `SKILL.md` with setup + usage; see the individual
subdirectories.
