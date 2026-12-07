#!/usr/bin/env bash
# claude-code-guard.sh -- Claude Code PreToolUse hook (matcher: Bash). Redirects raw tmux calls
# to the `tm` verbs and refuses tmux teardown outright. Exit 2 blocks the call and hands the
# message back to the model; exit 0 lets it through.
#
# Register in ~/.claude/settings.json under hooks.PreToolUse (matcher "Bash"):
#   {"type": "command", "command": "bash ~/Code/tmux-agents/scripts/claude-code-guard.sh", "timeout": 5000}
#
# Escape hatch: a command containing TM_RAW=1 passes. Anything not starting a tmux subcommand
# (e.g. `tmux -V`, `grep tmux`, a path with tmux in it) passes.
set -uo pipefail

cmd=$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("tool_input",{}).get("command",""))' 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0
case "$cmd" in *TM_RAW=1*) exit 0 ;; esac

# A tmux subcommand at the start of a command, after a separator, or inside $( ).
sub=$(printf '%s' "$cmd" | grep -oE '(^|[;&|(]|\$\()[[:space:]]*tmux([[:space:]]+-[A-Za-z]+([[:space:]]+[^[:space:]]+)?)*[[:space:]]+[a-z-]+' \
	| sed -E 's/.*tmux([[:space:]]+-[A-Za-z]+([[:space:]]+[^[:space:]]+)?)*[[:space:]]+//' | head -1)
[ -n "$sub" ] || exit 0

block() { printf 'tm-guard: raw `tmux %s` is blocked. %s\nRun `tm --help` or load the tmux skill. TM_RAW=1 in the command overrides when tm has no verb for it.\n' "$sub" "$1" >&2; exit 2; }

case "$sub" in
	kill-session|kill-window|kill-pane|kill-server|killw|killp)
		printf 'tm-guard: `tmux %s` refused. Tearing down sessions, windows or panes is a human decision: report what you would remove and ask.\n' "$sub" >&2; exit 2 ;;
	capture-pane|capturep)
		block 'Use `tm peek <target> [-n N] [--new]` for the screen, `tm wait <target>` to block until the agent is idle.' ;;
	send-keys|send|paste-buffer|pasteb|load-buffer|loadb)
		block 'Use `tm send <target> "text"` or `tm send <target> -f FILE [--wait]` for agents, `tm run <target> -- CMD` for shell panes.' ;;
	list-sessions|list-windows|list-panes|ls|lsw|lsp|display-message|display|has-session|has|show-options|show)
		block 'Use `tm ls [session]` for the inventory, `tm state <target>` for one pane, `tm resolve <query>` for a target.' ;;
	new-window|neww|new-session|new|split-window|splitw|respawn-pane|respawnp|respawn-window)
		block 'Use `tm spawn <session> <window> <cwd> [--prompt-file F] -- CMD` or `tm new <session>`.' ;;
	select-window|selectw|select-pane|selectp|switch-client|switchc|attach|attach-session|resize-pane|resizep)
		block 'That changes what Fran is looking at. tm addresses panes explicitly, so no verb needs the active window.' ;;
	*) exit 0 ;;
esac
