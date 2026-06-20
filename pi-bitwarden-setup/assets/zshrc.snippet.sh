# >>> pi-bitwarden-setup (bw-unlock helpers) >>>
# Provides bw-unlock / bw-lock / bw-openrouter-key. pi reads the OpenRouter
# key from Bitwarden via the !command in ~/.pi/agent/auth.json; this sources
# the helper that exports BW_SESSION for the shell.
[ -f "$HOME/.pi-bitwarden.sh" ] && source "$HOME/.pi-bitwarden.sh"
# <<< pi-bitwarden-setup <<<
