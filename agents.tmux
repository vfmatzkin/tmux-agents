#!/usr/bin/env bash
# tmux-agents entry point. TPM runs this on tmux start.
set -uo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPTS=$DIR/scripts
. "$SCRIPTS/helpers.sh"

jump_key=$(opt @agents-jump-key w)
reap_key=$(opt @agents-reap-key k)
yank_key=$(opt @agents-yank-key g)

if [ "$jump_key" != off ]; then
	# run-shell, not display-popup: the picker opens its own popup and has to
	# reopen it to move it, which only works from outside a popup
	tmux bind-key "$jump_key" run-shell -b "$SCRIPTS/pane-picker.sh"
fi

if [ "$reap_key" != off ]; then
	tmux bind-key "$reap_key" display-popup -E -w 90 -h 20 -T " reap " "$SCRIPTS/reaper.sh"
fi

if [ "$yank_key" != off ]; then
	tmux bind-key "$yank_key" display-menu -T "#[align=centre] copy " -x C -y C \
		"path     #{b:pane_current_path}" p "run-shell -b '$SCRIPTS/yank.sh path #{pane_id}'" \
		"branch" b "run-shell -b '$SCRIPTS/yank.sh branch #{pane_id}'" \
		"address  #{session_name}:#{window_index}.#{pane_index}" a "run-shell -b '$SCRIPTS/yank.sh address #{pane_id}'" \
		"title" t "run-shell -b '$SCRIPTS/yank.sh title #{pane_id}'"
fi

# New sessions land in this group instead of "other". Indexed, so a reload
# replaces the hook rather than stacking another copy.
if [ -n "$(opt @agents-default-group '')" ]; then
	tmux set-hook -g 'session-created[73]' "run-shell -b \"$SCRIPTS/pane-picker.sh --default-group #{q:session_name}\""
else
	tmux set-hook -gu 'session-created[73]'
fi

if [ "$(opt @agents-notify on)" = on ]; then
	tmux run-shell -b "$SCRIPTS/agent-watch.sh"
fi

# Opt-in, because it rewrites status-right. Prepending is safe even when
# another plugin owns that string: tmux-continuum only needs its script to be
# present somewhere in it, not first.
if [ "$(opt @agents-status off)" = on ]; then
	current=$(tmux show -gv status-right 2>/dev/null || true)
	case $current in
		*status-context.sh*) ;; # already installed, keep reloads idempotent
		*)
			tmux set -g status-right "#($SCRIPTS/status-context.sh '#{pane_current_path}')  $current"
			if [ "$(tmux show -gv status-right-length)" -lt 100 ] 2>/dev/null; then
				tmux set -g status-right-length 100
			fi
			;;
	esac
fi

# Opt-in session bar: the status line grows to two, sessions on top (only
# those in the current session's group, all of them when it has none) and
# windows below. Each session is clickable (MouseDown1Status already does
# switch-client on a session range). Pure format, no #(), so it follows a
# switch at once; the groups reach it through @agents-group on each session
# and @agents-current-group, kept by sync_groups and the hooks below.
# No commas inside styles: S: and #{?} split their arguments on them.
if [ "$(opt @agents-session-bar off)" = on ]; then
	"$SCRIPTS/pane-picker.sh" --sync-groups
	tmux set-hook -g 'client-session-changed[74]' "set -gF @agents-current-group '#{@agents-group}'"
	tmux set-hook -g 'client-attached[74]' "set -gF @agents-current-group '#{@agents-group}'"
	# visiting a window clears its unseen dot
	tmux set-hook -g 'session-window-changed[75]' 'set -wu @agents-unseen'
	tmux set-hook -g 'client-session-changed[75]' 'set -wu @agents-unseen'

	# in the bar: not ignored, and in the current group (or no group is current)
	show='#{||:#{==:#{@agents-current-group},},#{==:#{@agents-group},#{@agents-current-group}}}'
	for name in $(opt @agents-ignore-sessions ''); do
		show="#{&&:$show,#{!=:#{session_name},$name}}"
	done
	# Its own dark band, so it reads as chrome rather than pane output; the
	# current session is a pill in the status colour, attached to its windows
	# line below. Inside a tmux list, so on a narrow client it scrolls to keep
	# the current session in view, with < and > marking what is cut off.
	# Under 100 columns long names shorten to 12.
	band=$(opt @agents-session-bar-bg colour235)
	base="#[bg=$band]#[fg=themelightgrey]#[nobold]"
	sname='#{?#{e|<:#{client_width},100},#{=/12/…:session_name},#{session_name}}'
	# a bar after each session, so names with spaces do not run together
	sep='#[fg=themedarkgrey]│#[fg=themelightgrey]'
	# a dot when an agent in one of its windows finished while you were away
	unseen='#{W:#{@agents-unseen}}'
	# parked (@agents-parked, kept by resources.sh): a lavender name when every
	# agent in the session is parked, a lavender ○ when only some are
	pkname='#{?#{==:#{@agents-parked},all},#[fg=colour183],}'
	pkmark='#{?#{==:#{@agents-parked},some},#[fg=colour183] ○#[fg=themelightgrey],}'
	item="#[range=session|#{session_id}] $pkname$sname#[fg=themelightgrey]$pkmark#{?$unseen,#[fg=themeyellow] ●#[fg=themelightgrey],} #[norange]$sep"
	current="#[list=focus]#[range=session|#{session_id}]#[bg=themegreen]#[fg=themeblack]#[bold] $sname#{?#{@agents-parked}, ○,}#{?$unseen, ●,} #[norange]$base$sep#[list=on]"
	badge="#[fg=themegreen]#[bold] #{?#{@agents-current-group},#{@agents-current-group},all} #[nobold]#[fg=themedarkgrey]│$base"
	list="#[list=on]#[list=left-marker]<#[list=right-marker]>#[list=on]"
	# A rule between the two lines, so they do not read as one: an overline
	# when the bar is the lower line, an underline when it is the upper.
	line=$(opt @agents-session-bar-line top)
	if [ "$line" = bottom ]; then
		rule='#[overline]'
	else
		rule='#[underscore]#[us=themedarkgrey]'
	fi

	# start from the defaults, so a reload never stacks on its own output
	tmux set -gu status-format
	windows=$(tmux show -gv 'status-format[0]')
	tmux set -g status 2
	tmux set -g @agents-session-bar-text "#[fill=$band]#[bg=$band]$rule#[align=left]$badge$list#{S:#{?$show,$item,},#{?$show,$current,}}"
	# fill paints no attributes, so spaces carry the rule out to the client
	# width. w: counts the two list markers, hence the +2.
	pad="#[nolist]#[fg=themedarkgrey]#{R: ,#{e|-:#{e|+:#{client_width},2},#{w;E:@agents-session-bar-text}}}"
	sessions="#{E:@agents-session-bar-text}$pad"
	# which line holds the sessions: top (above the windows) or bottom
	if [ "$line" = bottom ]; then
		tmux set -g 'status-format[0]' "$windows"
		tmux set -g 'status-format[1]' "$sessions"
	else
		tmux set -g 'status-format[0]' "$sessions"
		tmux set -g 'status-format[1]' "$windows"
	fi
else
	tmux set-hook -gu 'client-session-changed[74]'
	tmux set-hook -gu 'client-attached[74]'
	tmux set-hook -gu 'session-window-changed[75]'
	tmux set-hook -gu 'client-session-changed[75]'
fi

# a trailing test that happens to be false must not look like a failed plugin
exit 0
