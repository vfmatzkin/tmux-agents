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
	# Under 100 columns (a phone) each line gets a twin below it, so every
	# label is two rows tall to tap. tmux counts status lines per session, so
	# the session follows the size of the client that last used it.
	tall='set -F status "#{?#{e|<:#{client_width},100},4,2}"'
	for h in client-resized client-attached client-session-changed client-active; do
		tmux set-hook -g "$h[76]" "$tall"
	done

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
	narrow='#{e|<:#{client_width},100}'
	sname="#{?$narrow,#{=/12/…:session_name},#{session_name}}"
	# a bar after each session, so names with spaces do not run together
	sep='#[fg=themedarkgrey]│#[fg=themelightgrey]'
	# a dot when an agent in one of its windows finished while you were away
	unseen='#{W:#{@agents-unseen}}'
	# a lavender name when every agent in the session is parked
	# (@agents-session-parked, kept by resources.sh)
	pkname='#{?#{==:#{@agents-session-parked},all},#[fg=colour183],}'
	item="#[range=session|#{session_id}] $pkname$sname#[fg=themelightgrey]#{?$unseen,#[fg=themeyellow] ●#[fg=themelightgrey],} #[norange]$sep"
	current="#[list=focus]#[range=session|#{session_id}]#[bg=themegreen]#[fg=themeblack]#[bold] $sname#{?$unseen, ●,} #[norange]$base$sep#[list=on]"
	# a group with an icon in @agents-group-icons ("name=icon ...") shows the icon
	group='#{@agents-current-group}'
	for pair in $(opt @agents-group-icons 'work=▣'); do
		group="#{?#{==:#{@agents-current-group},${pair%%=*}},${pair#*=},$group}"
	done
	group="#{?#{@agents-current-group},$group,all}"
	badge="#[fg=themegreen]#[bold] $group #[nobold]#[fg=themedarkgrey]│$base"
	# the twins: same ranges and widths, text blanked to spaces
	blank_name="#{R: ,#{w:$sname}}#{?$unseen,  ,}"
	item_twin="#[range=session|#{session_id}] $blank_name #[norange]$sep"
	current_twin="#[list=focus]#[range=session|#{session_id}]#[bg=themegreen] $blank_name #[norange]$base$sep#[list=on]"
	badge_twin=" #{R: ,#{w:$group}} #[fg=themedarkgrey]│$base"
	jump_button='' jump_twin=''
	# A dedicated control range keeps the session and window clicks. Not 7 to 9:
	# tmux binds those by default (9 is a "Kill pane?" menu).
	if [ "$jump_key" != off ] && tmux bind-key -n MouseUp1Control3 run-shell -b "$SCRIPTS/pane-picker.sh" 2>/dev/null; then
		jump_button="#[range=control|3]#[fg=themegreen]#[bold] ⌕ #[norange]$base$sep"
		jump_twin="#[range=control|3]   #[norange]$base$sep"
	fi
	# Fully parked sessions leave the list for a group at its end, behind a
	# button that counts them and folds them out (@agents-parked-open, one
	# state for every client). The current session always stays in the list.
	# The button sits after the list, so a narrow client never scrolls it off,
	# and there an open group replaces the live sessions, which leave no room.
	live=$show flipped=0 parked='' parked_twin='' button='' button_twin=''
	if tmux bind-key -n MouseUp1Control4 set -gF @agents-parked-open '#{?#{@agents-parked-open},,1}' 2>/dev/null; then
		is_parked="#{&&:$show,#{==:#{@agents-session-parked},all}}"
		live="#{&&:$show,#{!=:#{@agents-session-parked},all}}"
		count="#{w:#{S:#{?$is_parked,x,},}}"
		open='#{@agents-parked-open}'
		flipped="#{&&:$narrow,#{&&:$open,$count}}"
		parked="#{?$open,#{S:#{?$is_parked,$item,},},}"
		parked_twin="#{?$open,#{S:#{?$is_parked,$item_twin,},},}"
		label=" ○ $count #{?$open,◂,▸} "
		button="#{?$count,#[nolist]#[range=control|4]#[fg=colour183]$label#[norange]$base$sep,}"
		button_twin="#{?$count,#[nolist]#[range=control|4]#{R: ,#{w:$label}}#[norange]$base$sep,}"
	fi
	list="#[list=on]#[list=left-marker]<#[list=right-marker]>#[list=on]"
	list_twin="#[list=on]#[list=left-marker] #[list=right-marker] #[list=on]"
	# A rule between the two lines, so they do not read as one: an overline
	# when the bar is the lower line, an underline when it is the upper.
	line=$(opt @agents-session-bar-line top)
	# with twins the rule goes on the outer one of the pair
	if [ "$line" = bottom ]; then
		rule='#[overline]' rule_twin=''
	else
		rule="#{?$narrow,,#[underscore]#[us=themedarkgrey]}" rule_twin='#[underscore]#[us=themedarkgrey]'
	fi

	# start from the defaults, so a reload never stacks on its own output
	tmux set -gu status-format
	windows=$(tmux show -gv 'status-format[0]')
	window_label='#{T:window-status-format}'
	current_label='#{T:window-status-current-format}'
	# the windows twin: every label and status-left blanked, status-right dropped
	windows_twin=${windows//"$window_label"/"#{R: ,#{w:$window_label}}"}
	windows_twin=${windows_twin//"$current_label"/"#{R: ,#{w:$current_label}}"}
	left='#{T;=/#{status-left-length}:status-left}'
	windows_twin=${windows_twin/"$left"/"#{R: ,#{w:$left}}"}
	windows_twin=${windows_twin/'#{T;=/#{status-right-length}:status-right}'/}
	windows_twin=${windows_twin/'#[list=left-marker]<#[list=right-marker]>'/'#[list=left-marker] #[list=right-marker] '}
	tmux set -g status 2
	tmux set -g @agents-session-bar-text "#[fill=$band]#[bg=$band]$rule#[align=left]$jump_button$badge$list#{?$flipped,,#{S:#{?$live,$item,},#{?$show,$current,}}}$parked$button"
	# fill paints no attributes, so spaces carry the rule out to the client
	# width. w: counts the two list markers, hence the +2.
	pad="#[nolist]#[fg=themedarkgrey]#{R: ,#{e|-:#{e|+:#{client_width},2},#{w;E:@agents-session-bar-text}}}"
	sessions="#{E:@agents-session-bar-text}$pad"
	tmux set -g @agents-session-bar-twin "#[fill=$band]#[bg=$band]$rule_twin#[align=left]$jump_twin$badge_twin$list_twin#{?$flipped,,#{S:#{?$live,$item_twin,},#{?$show,$current_twin,}}}$parked_twin$button_twin"
	sessions_twin="#{E:@agents-session-bar-twin}${pad//session-bar-text/session-bar-twin}"
	# Lines go through options, so #{?} picks one without splitting the
	# formats on their commas. Wide: the first two lines show, as before.
	# Narrow (status 4): each line, then its twin.
	tmux set -g @agents-bar-windows "$windows"
	tmux set -g @agents-bar-windows-twin "$windows_twin"
	tmux set -g @agents-bar-sessions "$sessions"
	tmux set -g @agents-bar-sessions-twin "$sessions_twin"
	if [ "$line" = bottom ]; then first=windows second=sessions; else first=sessions second=windows; fi
	tmux set -g 'status-format[0]' "#{E:@agents-bar-$first}"
	tmux set -g 'status-format[1]' "#{?$narrow,#{E:@agents-bar-$first-twin},#{E:@agents-bar-$second}}"
	tmux set -g 'status-format[2]' "#{E:@agents-bar-$second}"
	tmux set -g 'status-format[3]' "#{E:@agents-bar-$second-twin}"
	# a reload: drop stale per-session counts, then size each client's session
	tmux list-sessions -F '#{session_id}' | while read -r id; do tmux set -u -t "$id" status; done
	tmux list-clients -F '#{session_id} #{client_width}' | while read -r id w; do
		tmux set -t "$id" status "$([ "$w" -lt 100 ] && echo 4 || echo 2)"
	done
else
	tmux set-hook -gu 'client-session-changed[74]'
	tmux set-hook -gu 'client-attached[74]'
	tmux set-hook -gu 'session-window-changed[75]'
	tmux set-hook -gu 'client-session-changed[75]'
	for h in client-resized client-attached client-session-changed client-active; do
		tmux set-hook -gu "$h[76]"
	done
fi

# a trailing test that happens to be false must not look like a failed plugin
exit 0
