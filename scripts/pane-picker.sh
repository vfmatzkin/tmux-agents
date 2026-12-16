#!/usr/bin/env bash
# Tree picker for tmux, in the shape of choose-tree: sessions, then windows,
# then panes. The real window switches underneath the popup as the selection
# moves. Enter keeps it, Esc goes back to where you started, and a ● marks that
# starting row so it stays findable while you browse.
#
# Agent state comes from agent-scan.sh: ✱ waits on you, ◐ is working, shown on
# the leaf row only. ^T filters to just the ones waiting. A cwd that no longer
# exists is shown in red, which is how dead worktree sessions announce
# themselves.
#
# A multi-window session can be folded shut too, independently of whatever
# fold state its own windows are in: left on a window with nothing left of
# its own to close bubbles up and folds the session; left/right on the
# folded header (re)opens it. Folding never touches the windows' own state,
# so reopening a session shows them exactly as they were left.
#
# ^X kills the pane, window or session under the cursor (kill-pane,
# kill-window or kill-session, picked by what the row's target looks like).
# It is a two-step press: the first arms it and turns the prompt into a
# confirmation, the second (on the same row) actually kills. Moving, or
# folding/unfolding, disarms it, so an old arm can never fire on a row you
# only revisited later.
#
# ^V moves a window (or a pane, broken out into its own window) to another
# session. It is a grab-and-drop: the first press on a window grabs it and
# the prompt says so, then any row of another session is a drop target and
# ^V there moves it to the end of that session. Unlike a kill arm, a grab
# survives browsing, folding and even nudging the popup, because you need to
# walk to the destination. ^V on the grabbed row again lets go.
#
# ^N puts the grabbed window in a session named by whatever is typed in the
# query, creating that session if it does not exist yet. With nothing
# grabbed it just creates the session, empty, in the directory of the row
# under the cursor, and jumps to it. With nothing typed either, the name
# comes from the grabbed window.
#
# ^⇧↑ and ^⇧↓ reorder. On a window row the window swaps places with its
# neighbour in the session (swap-window). On a session header, or the single
# row a one-window session is printed as, the session moves instead: tmux
# keeps sessions sorted by name and has no order of its own, so the picker
# keeps one in @agents-session-order and sorts by it, listed sessions first,
# the rest after them by name. On a pane row the pane swaps with its
# neighbour in the window. Nothing happens at either edge.
#
# Sessions can be labelled with a group (work, personal, anything), and the
# picker shows one group at a time as tabs: ⇥ and ⇧⇥ cycle them, "other"
# holds the unlabelled sessions and "all" shows everything. tmux has no such
# thing, so the labels live in a file (@agents-groups-file), one
# "session<TAB>group" per line. A file rather than a tmux option, because it
# has to outlive the server. A killed session keeps its line, so a session
# recreated under the same name lands back in its group. ^G labels the
# session under the cursor: the query stops filtering and becomes the group
# name, prefilled with the current one, ⏎ sets it, an empty ⏎ clears it, esc
# or ^G again cancels. The picker opens on the origin session's tab, and ^N
# puts a new session in the tab you are on.
#
# The origin (●) follows its pane through moves and swaps, so esc still
# returns you to the same pane even after it has changed address. A grab
# follows the same way.
#
# shift-arrows (or alt-arrows) walk the popup around a 3x3 grid, so it can be
# pushed off whatever you are trying to look at. It cannot be the tmux prefix:
# tmux hands a popup every key it receives, prefix included, so the binding has
# to be one fzf itself sees. tmux also cannot move a popup that is already open
# (-x/-y/-w/-h are ignored on one), so this runs as a driver loop: fzf exits,
# the driver reopens it one step over with the query and selection carried over.
#
# Each row carries three tab-separated fields:
#   1 switch-client target   2 tree label (shown)   3 flat label (shown while typing)
set -uo pipefail

DIR=$(cd "$(dirname "$0")" && pwd)
SELF=$DIR/$(basename "$0")
. "$DIR/helpers.sh"

GROUPS_FILE=$(opt @agents-groups-file "${XDG_STATE_HOME:-$HOME/.local/state}/tmux-agents/groups")
# Sessions folded shut, one name per line. Kept across opens, unlike window
# folds, so a session you closed stays closed next time.
FOLDS_FILE=$(opt @agents-folds-file "${XDG_STATE_HOME:-$HOME/.local/state}/tmux-agents/folded")

# Kept by resources.sh in the background. The picker only reads these, so a
# slow docker or ssh never delays it.
RES_CACHE=${TMPDIR:-/tmp}/tmux-agents-resources
RES_STOPPING=$RES_CACHE.stopping

# The header's resources line, from the cache: the configured command's
# output, then how many stacks are live, then the cache's age once stale.
# Prints nothing when neither is configured, or while the details are hidden
# (^R, @agents-picker-details, kept in the server so it holds across opens).
# $1 is the width to wrap at, on the " · " separators; 0 or empty, no wrap.
resources_line() {
	local cmd stacks
	[ "$(opt @agents-picker-details off)" = on ] || return 0
	cmd=$(opt @agents-resources-command '')
	stacks=$(opt @agents-stacks off)
	[ -z "$cmd" ] && [ "$stacks" != on ] && return 0
	awk -F'\t' -v now="$(date +%s)" -v stacks="$stacks" -v maxw="${1:-0}" '
		$1 == "T" { t = $2 }
		$1 == "R" { r = $2 }
		$1 == "S" { n++ }
		END {
			D = "\033[38;5;250m"; R0 = "\033[0m"
			if (t == "") { printf "%sresources: collecting%s\n", D, R0; exit }
			gsub(/ warn /, " " R0 "\033[33mwarn" R0 D " ", r)
			gsub(/ block /, " " R0 "\033[1;31mblock" R0 D " ", r)
			line = r
			if (stacks == "on")
				line = line (line != "" ? " · " : "") (n + 0) " stack" (n == 1 ? "" : "s")
			age = now - t
			if (age >= 120) line = line sprintf(" (%dm old)", age / 60)
			else if (age >= 45) line = line sprintf(" (%ds old)", age)
			if (maxw <= 0) { printf "%s%s%s\n", D, line, R0; exit }
			n = split(line, seg, / +· +/)
			cur = ""
			for (i = 1; i <= n; i++) {
				cand = cur == "" ? seg[i] : cur " · " seg[i]
				if (cur != "" && vis(cand) > maxw) { printf "%s%s%s\n", D, cur, R0; cur = seg[i] }
				else cur = cand
			}
			if (cur != "") printf "%s%s%s\n", D, cur, R0
		}
		# visible width: no colour codes, one column per UTF-8 character
		function vis(t) { gsub(/\033\[[0-9;]*m/, "", t); gsub(/[\200-\277]/, "", t); return length(t) }
		' "$RES_CACHE" 2>/dev/null || printf '\033[38;5;250mresources: collecting\033[0m\n'
}

# "project<TAB>dir" of each running stack whose directory holds a pane of
# session $1, minus those already being stopped.
session_stacks() {
	tmux list-panes -s -t "=$1" -F '#{pane_current_path}' 2>/dev/null \
		| awk -v cache="$RES_CACHE" -v stopping="$RES_STOPPING" '
			BEGIN {
				while ((getline l < cache) > 0) { split(l, a, "\t"); if (a[1] == "S") { ns++; SP[ns] = a[2]; SW[ns] = a[3] } }
				while ((getline l < stopping) > 0) STOP[l] = 1
			}
			{
				for (j = 1; j <= ns; j++)
					if (SW[j] != "" && ($0 == SW[j] || index($0, SW[j] "/") == 1) && !(SP[j] in STOP) && !seen[SP[j]]++)
						print SP[j] "\t" SW[j]
			}'
}

# ------------------------------------------------------------------- groups
# Tabs are held internally as the group name, "-" for the unlabelled
# sessions and "*" for all of them. Neither can be a group name.

# "session<TAB>group" for every live session, group empty when unlabelled.
session_groups() {
	tmux list-sessions -F '#{session_name}' 2>/dev/null \
		| awk -F'\t' -v gf="$GROUPS_FILE" -v ignore=" $(opt @agents-ignore-sessions '') " '
			BEGIN { while ((getline l < gf) > 0) { split(l, a, "\t"); g[a[1]] = a[2] } }
			index(ignore, " " $0 " ") { next }
			{ print $0 "\t" g[$0] }'
}

# Tabs in display order: groups by name, then "other" if anything is
# unlabelled, then "all". Only groups with a live session get a tab.
tab_list() {
	local sg
	sg=$(session_groups)
	printf '%s\n' "$sg" | awk -F'\t' '$2 != "" { print $2 }' | sort -u
	printf '%s\n' "$sg" | awk -F'\t' '$1 != "" && $2 == "" { f = 1 } END { if (f) print "-" }'
	[ "$(opt @agents-all-tab on)" = on ] && printf '*\n'
	return 0
}

# The tab in file $1, or "all" when it names a group that has no tab left.
current_tab() {
	local t tabs
	t=$(cat "${1:-/dev/null}" 2>/dev/null || true)
	# captured first: grep -q exits early, and under pipefail the SIGPIPE it
	# leaves tab_list with would read as no match
	tabs=$(tab_list)
	# a tab that is gone falls back to "all", or the first tab when that is hidden
	if [ -n "$t" ] && printf '%s\n' "$tabs" | grep -qxF -- "$t"; then printf '%s' "$t"
	elif printf '%s\n' "$tabs" | grep -qxF -- '*'; then printf '*'
	else printf '%s' "$(printf '%s\n' "$tabs" | head -1)"; fi
}

# Keep only the agent-scan rows (session in field 2) of sessions in tab $1.
in_tab() {
	awk -F'\t' -v tab="$1" -v gf="$GROUPS_FILE" '
		BEGIN { while ((getline l < gf) > 0) { split(l, a, "\t"); g[a[1]] = a[2] } }
		tab == "*" || g[$2] == tab || (tab == "-" && g[$2] == "")'
}

# Put session $1 in group $2, or take it out of any group when $2 is empty.
set_group() {
	local f=$GROUPS_FILE
	mkdir -p "$(dirname "$f")"
	{
		[ -f "$f" ] && awk -F'\t' -v s="$1" '$1 != s' "$f"
		if [ -n "$2" ]; then printf '%s\t%s\n' "$1" "$2"; fi
	} >"$f.tmp.$$" && mv "$f.tmp.$$" "$f"
	[ "$(opt @agents-session-bar off)" = on ] && sync_groups
	return 0
}
# Mirror the groups file into a per-session @agents-group option, and the
# current session's group into the global @agents-current-group, so the
# session bar (a pure format, which cannot read files) can filter on them.
sync_groups() {
	local id name grp
	# by session id: names with spaces or dots do not resolve as a -t target
	while IFS=$'\t' read -r id grp; do
		if [ -n "$grp" ]; then tmux set -t "$id" @agents-group "$grp"
		else tmux set -u -t "$id" @agents-group; fi
	done < <(tmux list-sessions -F '#{session_id}	#{session_name}' 2>/dev/null \
		| awk -F'\t' -v gf="$GROUPS_FILE" '
			BEGIN { while ((getline l < gf) > 0) { split(l, a, "\t"); g[a[1]] = a[2] } }
			{ print $1 "\t" g[$2] }')
	# from the most recently active client: a bare display -p resolves to the
	# newest session, so one created in the background would change the group
	grp=$(tmux list-clients -F '#{client_activity}	#{@agents-group}' 2>/dev/null | sort -rn | head -1)
	tmux set -g @agents-current-group "${grp#*$'\t'}"
}

# Shared by every mode that reruns from inside fzf. They inherit the file
# locations as PICKER_* from the environment the popup exported.

# The tab bar on top of the key help. The bar is rebuilt on every reload,
# since a ^G can add or empty a group.
# Colours: no faint text (SGR 2) and nothing darker than 247, since the popup
# background (themedarkgrey) is itself a mid grey. Keys are bright,
# descriptions soft, so the eye finds the key first.
HK=$'\033[1;38;5;117m' # key
HT=$'\033[38;5;252m'   # description, inactive tab
HG=$'\033[38;5;248m'   # column heading, legend
HA=$'\033[1;38;5;235;48;5;117m' # active tab
HP=$'\033[38;5;183m'   # parked, same lavender as the rows
H0=$'\033[0m'

# $1: columns to wrap the resources line at; "-" leaves it out (sizing the
# popup on everything else); empty reads the open popup's width.
picker_header() {
	local cur t label line="" rw=${1:-} _w
	if [ -z "$rw" ]; then
		rw=0
		[ -n "${PICKER_SIZE:-}" ] && [ -s "$PICKER_SIZE" ] && read -r _w _ _ <"$PICKER_SIZE" && rw=$((_w - 4))
	fi
	[ "$rw" != - ] && resources_line "$rw"
	cur=$(current_tab "$PICKER_TAB")
	while read -r t; do
		case $t in -) label=other ;; '*') label=all ;; *) label=$t ;; esac
		if [ "$t" = "$cur" ]; then
			line+="$HA $label $H0 "
		else
			line+="$HT $label $H0 "
		fi
	done < <(tab_list)
	# lean by default: the tabs and the one key that brings the rest back
	if [ "$(opt @agents-picker-details off)" != on ]; then
		printf '%s  %s^R%s %skeys%s' "$line" "$HK" "$H0" "$HT" "$H0"
		return
	fi
	printf '%s  %s^R%s %sless%s\n' "$line" "$HK" "$H0" "$HT" "$H0"
	# three aligned columns, padded by hand: printf widths count bytes, and
	# the arrows and symbols here are multibyte
	k() { printf '%s%s%s' "$HK" "$1" "$H0"; }
	d() { printf '%s%s%s' "$HT" "$1" "$H0"; }
	printf '%s\n' "${HG} MOVE            ACT                 VIEW${H0}"
	printf ' %s    %s   %s  %s   %s   %s\n' "$(k '⏎')" "$(d 'stay    ')" "$(k '^X')" "$(d 'kill (twice) ')" "$(k '⇥')" "$(d 'tab')"
	printf ' %s   %s   %s  %s   %s  %s\n' "$(k '→←')" "$(d 'fold    ')" "$(k '^V')" "$(d 'grab / drop  ')" "$(k '^T')" "$(d 'waiting')"
	printf ' %s  %s   %s  %s   %s  %s\n' "$(k '⇧↑↓')" "$(d 'nudge   ')" "$(k '^N')" "$(d 'new session  ')" "$(k '^G')" "$(d 'group')"
	printf ' %s %s   %s  %s   %s  %s\n' "$(k '^⇧↑↓')" "$(d 'reorder ')" "$(k '^P')" "$(d 'park         ')" "$(k '^D')" "$(d 'stop stack')"
	printf ' %s  %s\n' "$(k 'esc')" "$(d 'back')"
	printf '%s' "${HG} ● here  ✱ waiting  ${HP}○ parked${HG}  ▸ folded  ◆ stack${H0}"
}

# The prompt is state: it names the elided path prefix by default, the
# session being labelled during a ^G, and the grabbed window while a move is
# in progress. Every mode that resets the prompt goes through here, so a
# grab or a label in progress is never silently forgotten on screen.
picker_prompt() {
	local grab prefix label
	label=$(cat "$PICKER_LABEL" 2>/dev/null || true)
	if [ -n "$label" ]; then
		printf 'group %s as ▸ ⏎ sets, empty clears, esc cancels> ' "$label"
		return
	fi
	grab=$(cat "$PICKER_GRAB" 2>/dev/null || true)
	if [ -n "$grab" ]; then
		printf 'moving %s ▸ ^V drops it on a session, ^N makes one named by the query> ' "$grab"
		return
	fi
	prefix=$(cat "$PICKER_PFX" 2>/dev/null || true)
	prefix=${prefix:+$prefix }
	printf '%s> ' "${prefix:-jump }"
}

# Row number of a target in the rows file, falling back from pane to its
# window to its session, so a cursor always lands near where it was.
row_of() {
	local pos
	pos=$(cut -f1 "$PICKER_ROWS" | grep -nxF -- "$1" | head -1 | cut -d: -f1)
	[ -z "$pos" ] && pos=$(cut -f1 "$PICKER_ROWS" | grep -nxF -- "${1%.*}" | head -1 | cut -d: -f1)
	[ -z "$pos" ] && pos=$(cut -f1 "$PICKER_ROWS" | grep -nxF -- "${1%%:*}" | head -1 | cut -d: -f1)
	# a single-window session has no header row, only its window
	[ -z "$pos" ] && pos=$(awk -F'\t' -v s="${1%%:*}:" 'index($1, s) == 1 { print NR; exit }' "$PICKER_ROWS")
	printf '%s' "${pos:-1}"
}

# Rebuild the rows and print the fzf actions that swap them in with the
# cursor on $1. reload-sync, so pos lands after the new list is in place
# rather than racing it.
reload_at() {
	# a stat when the cache is fresh, a background refresh when it is not
	"$DIR/resources.sh" kick >/dev/null 2>&1
	build_rows "$(cat "$PICKER_ORIGFILE")" "$PICKER_EXPAND" "$PICKER_PFX" "$PICKER_FOLDSESS" "$PICKER_TAB" >"$PICKER_ROWS"
	printf 'reload-sync(cat %s)+pos(%s)+change-prompt(%s)+transform-header("$PICKER_SELF" --header)' \
		"$PICKER_ROWS" "$(row_of "$1")" "$(picker_prompt)"
}

# Popup width and height for rows file $1 on client $2, as "w h". tmux cannot
# resize an open popup, so anything that changes this (a tab with more or
# fewer rows, the client resizing) has to reopen it.
popup_geometry() {
	local cw ch rows width hlines hwidth w h
	read -r cw ch < <(tmux display-message -p -t "$2" '#{client_width} #{client_height}')
	# size on the tree column only; the flat column shown while typing is wider,
	# and fzf scrolls it horizontally to keep the match in view
	read -r rows width < <(awk -F'\t' '
		{ n++; s = $2; gsub(/\033\[[0-9;]*m/, "", s); gsub(/[\200-\277]/, "", s); sub(/[[:space:]]+$/, "", s)
		  if (length(s) > w) w = length(s) }
		END { print n + 0, w + 0 }' "$1")
	# the tabs and key grid count toward the width; the resources line does
	# not, it wraps to whatever width the rest needs
	hwidth=$(picker_header - | awk '
		{ s = $0; gsub(/\033\[[0-9;]*m/, "", s); gsub(/[\200-\277]/, "", s); if (length(s) > w) w = length(s) }
		END { print w + 0 }')
	[ "$hwidth" -gt "$width" ] && width=$hwidth

	# fzf chrome with --info=inline: prompt line + the header (resources,
	# tabs, key help), plus two borders. A longer list than this just scrolls
	# inside fzf. tmux refuses to draw a popup larger than the client or
	# smaller than its borders, so clamp both ends: the floors keep it
	# legible, the client caps keep it drawable.
	w=$((width + 6))
	[ "$w" -gt $((cw - 4)) ] && w=$((cw - 4))
	[ "$w" -lt 10 ] && w=10
	[ "$w" -gt "$cw" ] && w=$cw
	hlines=$(picker_header $((w - 4)) | awk 'END { print NR }')

	h=$((rows + hlines + 3))
	[ "$h" -gt $((ch - 4)) ] && h=$((ch - 4))
	[ "$h" -lt 7 ] && h=7
	[ "$h" -gt "$ch" ] && h=$ch

	printf '%s %s' "$w" "$h"
}

# Move a window or pane ($1) into session $2, or onto window $2 with -k when
# $3 is "replace" (used to take over the placeholder window of a session
# just created). Prints the new address of what moved. The origin follows
# its own pane through the move, so esc keeps working afterwards.
#
# The client is switched to the destination first: if the source was the
# last window of the session the client sits in, that session dies with the
# move, and detach-on-destroy would otherwise throw the client (and this
# popup) out of tmux entirely.
do_move() {
	local src=$1 dst=$2 mode=${3:-append} origpane id
	origpane=$(tmux display-message -p -t "$(cat "$PICKER_ORIGFILE")" '#{pane_id}' 2>/dev/null || true)
	tmux switch-client -t "$dst" 2>/dev/null
	case $src in
		*.*)
			id=$(tmux display-message -p -t "$src" '#{pane_id}')
			if [ "$mode" = replace ]; then
				# break-pane has no -k: append, drop the placeholder, close the gap
				tmux break-pane -d -s "$src" -t "${dst%%:*}:" 2>/dev/null \
					&& tmux kill-window -t "$dst" 2>/dev/null \
					&& tmux move-window -r -t "${dst%%:*}:" 2>/dev/null
			else
				tmux break-pane -d -s "$src" -t "$dst:" 2>/dev/null
			fi
			;;
		*)
			id=$(tmux display-message -p -t "$src" '#{window_id}')
			if [ "$mode" = replace ]; then
				tmux move-window -k -d -s "$src" -t "$dst" 2>/dev/null
			else
				tmux move-window -d -s "$src" -t "$dst:" 2>/dev/null
			fi
			;;
	esac
	[ -n "$origpane" ] && tmux display-message -p -t "$origpane" \
		'#{session_name}:#{window_index}.#{pane_index}' >"$PICKER_ORIGFILE" 2>/dev/null
	tmux display-message -p -t "$id" '#{session_name}:#{window_index}' 2>/dev/null
}

# A swap changes the address of a window or pane but not its id. The origin
# and a pending grab are held as ids across one, then addressed again, so
# esc and ^V keep pointing at what they did before.
follow_start() {
	local grab
	F_ORIG=$(tmux display-message -p -t "$(cat "$PICKER_ORIGFILE")" '#{pane_id}' 2>/dev/null || true)
	F_GRAB=""
	grab=$(cat "$PICKER_GRAB" 2>/dev/null || true)
	case $grab in
		'') ;;
		*.*) F_GRAB=$(tmux display-message -p -t "$grab" '#{pane_id}' 2>/dev/null || true) ;;
		*)   F_GRAB=$(tmux display-message -p -t "$grab" '#{window_id}' 2>/dev/null || true) ;;
	esac
}
follow_end() {
	[ -n "$F_ORIG" ] && tmux display-message -p -t "$F_ORIG" \
		'#{session_name}:#{window_index}.#{pane_index}' >"$PICKER_ORIGFILE" 2>/dev/null
	case $F_GRAB in
		'') ;;
		%*) tmux display-message -p -t "$F_GRAB" '#{session_name}:#{window_index}.#{pane_index}' >"$PICKER_GRAB" 2>/dev/null ;;
		*)  tmux display-message -p -t "$F_GRAB" '#{session_name}:#{window_index}' >"$PICKER_GRAB" 2>/dev/null ;;
	esac
}

# The entry next to $2 in the list on stdin, above or below it ($1), or
# nothing at the edge. Indexes need not be contiguous: the neighbour is
# whatever the tree shows next.
neighbour() {
	awk -v dir="$1" -v cur="$2" '
		{ a[NR] = $0; if ($0 == cur) i = NR }
		END { j = (dir == "up") ? i - 1 : i + 1; if (i && j >= 1 && j <= NR) print a[j] }'
}

# tmux lists sessions by name and knows no other order. The picker keeps one
# of its own in @agents-session-order (rewritten by ^⇧↑/^⇧↓, or set in
# tmux.conf): listed sessions first, in that order, then the rest as tmux
# gave them. The sort is stable, so windows and panes stay in scan order.
order_sessions() {
	awk -F'\t' -v order=" $(opt @agents-session-order '') " -v OFS='\t' '
		{ r = index(order, " " $2 " "); print (r ? r : 1000000), $0 }' \
		| sort -s -t$'\t' -k1,1n \
		| cut -f2-
}

build_rows() {
	# $1 = origin target, $2 = file listing expanded "session:window" keys,
	# $3 = file to write the elided common path prefix into,
	# $4 = file listing folded session names, $5 = file holding the tab
	local expanded="" foldsess=""
	[ -n "${2:-}" ] && [ -f "$2" ] && expanded=$(tr '\n' ' ' <"$2")
	[ -n "${4:-}" ] && [ -f "$4" ] && foldsess=$(tr '\n' ' ' <"$4")

	"$DIR/agent-scan.sh" \
		| in_tab "$(current_tab "${5:-}")" \
		| order_sessions \
		| awk -F'\t' -v orig="$1" -v origwin="${1%.*}" -v home="$HOME" \
			-v ignore=" $(opt @agents-ignore-sessions '') " \
			-v expanded=" $expanded " -v foldsess=" $foldsess " -v pfile="${3:-/dev/null}" \
			-v now="$(date +%s)" -v cache="$RES_CACHE" -v stopping="$RES_STOPPING" '
		# running stacks, to mark the sessions whose directories hold one, and
		# parked panes
		BEGIN {
			while ((getline l < cache) > 0) {
				split(l, a, "\t")
				if (a[1] == "S") { ns++; SP[ns] = a[2]; SW[ns] = a[3] }
				if (a[1] == "P") PARKED[a[2]] = 1
			}
			while ((getline l < stopping) > 0) STOP[l] = 1
		}
		function base(p,   a, k) { k = split(p, a, "/"); return a[k] == "" ? "/" : a[k] }
		function tilde(p) {
			if (p == home) return "~"
			if (index(p, home "/") == 1) return "~" substr(p, length(home) + 1)
			return p
		}
		# a path is informative at the tail, so drop the middle rather than the end
		function shortp(p, n,   b) {
			if (length(p) <= n) return p
			b = "…/" base(p)
			return length(b) <= n ? b : "…" substr(b, length(b) - n + 2)
		}
		# What is worth showing of a path. A directory named after its own
		# session says nothing the header did not already say, and the prefix
		# every row shares is printed once in the prompt instead.
		function relp(p, s, keep,   b) {
			b = base(p)
			# a missing directory always stays on screen, in red: that is the
			# whole tell for a session whose worktree was deleted
			if (b == s && !keep) return ""
			if (usepfx) {
				if (p == prefix) return keep ? p : ""
				if (index(p, prefix "/") == 1) return substr(p, length(prefix) + 2)
			}
			return p
		}
		# a window auto-renamed from an agent binary is named after a bare
		# version, which tells you nothing. Fall back to the directory.
		function junk(s) { return s ~ /^[0-9]+(\.[0-9]+)+$/ }
		# how long ago the pane last changed idle/busy/none state, biggest
		# unit first, down to whichever one it actually reached, and no
		# trailing zero unit: "3m ago", "2h 15m ago", "1d ago", "1d 4h ago".
		# A day or more fades further, to mark it as stale.
		function actstr(epoch,   secs, d, h, m, out) {
			if (epoch == "") return ""
			secs = now - epoch
			if (secs < 0) secs = 0
			d = int(secs / 86400)
			h = int((secs % 86400) / 3600)
			m = int((secs % 3600) / 60)
			if (d > 0) out = h > 0 ? sprintf("%dd %dh ago", d, h) : sprintf("%dd ago", d)
			else if (h > 0) out = m > 0 ? sprintf("%dh %dm ago", h, m) : sprintf("%dh ago", h)
			else if (m > 0) out = sprintf("%dm ago", m)
			else out = "now"
			return sprintf("%s%s%s", (d > 0 ? "\033[38;5;247m" : D), out, R)
		}

		index(ignore, " " $2 " ") { next }
		{
			n++
			S[n]=$2; WI[n]=$3; WN[n]=$4; PI[n]=$5; NP[n]=$6; P[n]=tilde($8); OK[n]=$9; ST[n]=$10
			k = $2 SUBSEP $3
			if (!(k in SEENW)) { SEENW[k] = 1; WCOUNT[$2]++ }
			if ($10 == "idle") { WAIT[$2]++; WIDLE[k]++; SACT[$2]++ }
			if ($10 == "busy") { WBUSY[k]++; SACT[$2]++ }
			# parked: listed as parked and back at a shell, so no agent runs in it
			if (($1 in PARKED) && $10 == "none") { PPARK[$1] = 1; WPARK[k]++; SPK[$2]++ }
			if ($7 == 1) { APATH[k] = tilde($8); AOK[k] = $9 }
			AEPOCH[k] = $12
			for (j = 1; j <= ns; j++)
				if (SW[j] != "" && ($8 == SW[j] || index($8, SW[j] "/") == 1)) {
					if (SP[j] in STOP) SSTOP[$2] = 1; else SLIVE[$2] = 1
				}
		}
		END {
			D="\033[38;5;250m"; R="\033[0m"; Y="\033[33m"; RD="\033[31m"; C="\033[36m"; G="\033[32m"
			# parked gets its own hue, not just a dimmer grey, so it reads as a state
			PC="\033[38;5;183m"
			MARK = sprintf("%s●%s ", "\033[1;33m", R)
			GAP = "  "

			# the longest directory prefix every path shares, printed once
			cpn = split(P[1], cp, "/")
			for (i = 2; i <= n; i++) {
				m = split(P[i], q, "/"); k = 0
				while (k < cpn && k < m && cp[k + 1] == q[k + 1]) k++
				cpn = k
			}
			prefix = ""
			for (j = 1; j <= cpn; j++) prefix = (j == 1 ? cp[j] : prefix "/" cp[j])
			usepfx = (cpn >= 2 && length(prefix) >= 6)
			printf("%s", usepfx ? prefix : "") > pfile

			# A session whose agents are all parked (some parked, none idle or
			# busy) sinks below the live ones. Each pass keeps the session order.
			for (i = 1; i <= n; i++) SDOWN[S[i]] = (SPK[S[i]] > 0 && !SACT[S[i]])
			sidx = -1
			for (pass = 0; pass < 2; pass++) {
			cs = ""; cw = ""
			for (i = 1; i <= n; i++) {
				if (SDOWN[S[i]] != pass) continue
				if (S[i] != cs) {
					cs = S[i]; cw = ""; sidx++
					SC = SDOWN[S[i]] ? PC : C
					tag = WAIT[S[i]] ? sprintf("  %s%d✱%s", Y, WAIT[S[i]], R) : ""
					wtag = WAIT[S[i]] ? sprintf("  %d waiting", WAIT[S[i]]) : ""
					# parked panes beside live ones still show, as a count
					if (SPK[S[i]]) {
						tag = tag sprintf("  %s%d○%s", PC, SPK[S[i]], R)
						wtag = wtag sprintf("  %d parked", SPK[S[i]])
					}
					# ◆ a stack runs in a directory of this session, ◇ one is stopping
					stag = SLIVE[S[i]] ? "  " G "◆" R : (SSTOP[S[i]] ? "  " D "◇" R : "")
					if (stag != "") wtag = wtag (SLIVE[S[i]] ? "  stack" : "  stopping")
					# one window means the header would only repeat what the row
					# below it says, so the two are printed as a single line
					if (WCOUNT[S[i]] == 1) tag = ""
					else tag = tag stag
					sfold[S[i]] = (WCOUNT[S[i]] > 1) && (index(foldsess, " " S[i] " ") > 0)
					# a session folded shut is its own target: unlike the
					# unfolded header, it is not skipped while browsing, since
					# it is the only row left standing in for the session
					if (WCOUNT[S[i]] > 1) {
						# same 2-char width as a window row glyph column
						# (✱/◐/space + space), so the index lines up either way
						sind = sfold[S[i]] ? D "▸" R : D "▾" R
						printf "%s\t%s%s %s%-2d%s %s%s%s%s\t%s%s%s\n", \
							S[i], GAP, sind, D, sidx, R, SC, S[i], R, tag, GAP, S[i], wtag
					}
				}
				# folded: none of this session windows/panes are shown
				if (sfold[S[i]]) continue
				if (WI[i] != cw) {
					cw = WI[i]
					k = S[i] SUBSEP WI[i]
					multi = (NP[i] > 1)
					open = (multi && index(expanded, " " S[i] ":" WI[i] " ") > 0)
					# ▸ says right will drill in, ▾ says left will fold it back up
					ind = !multi ? "  " : (open ? D "▾ " R : D "▸ " R)
					# a folded window is the leaf, so it wears the state of whatever
					# is inside it and the origin mark for any of its panes
					leaf = !open
					agg = WIDLE[k] ? "idle" : (WBUSY[k] ? "busy" : (WPARK[k] ? "parked" : "none"))
					g = (!leaf) ? "  " : (agg == "idle") ? Y "✱ " R : (agg == "busy") ? D "◐ " R : (agg == "parked") ? PC "○ " R : "  "
					sw = (!leaf) ? "" : (agg == "idle") ? "waiting" : (agg == "busy") ? "working" : (agg == "parked") ? "parked" : ""
					# a folded window with live and parked panes: the second glyph
					# column, a space otherwise, carries the parked mark
					if (leaf && agg != "parked" && agg != "none" && WPARK[k]) {
						g = substr(g, 1, length(g) - length(R) - 1) PC "○" R
						sw = sw " parked"
					}
					wc = (leaf && agg == "parked") ? PC : D
					wp = shortp(relp(APATH[k], S[i], !AOK[k]), 46)
					pc = AOK[k] ? D : RD
					wl = junk(WN[i]) ? base(APATH[k]) : WN[i]
					m = (leaf && S[i] ":" WI[i] == origwin) ? MARK : GAP
					act = actstr(AEPOCH[k])
					if (WCOUNT[S[i]] == 1) {
						# This row stands in for its whole session, so it sits at the
						# session indent. The fold marker moves to the end of the
						# label rather than taking the column that indent needs.
						lbl = sprintf("%s%s%s%s  %s%s%s", SC, S[i], R, stag, wc, wl, R)
						if (multi) lbl = lbl sprintf(" %s%s%s", D, (open ? "▾" : "▸"), R)
						if (wp != "") {
							pad = 20 - length(S[i]) - length(wl) - (stag != "" ? 3 : 0)
							if (pad < 1) pad = 1
							lbl = lbl sprintf("%*s%s%s%s", pad, "", pc, wp, R)
						}
						if (act != "") lbl = lbl "  " act
						printf "%s:%s\t%s%s%s%-2d%s %s\t%s%s  %s%s%s  %s  %s  %s %s  %s%s\n", \
							S[i], WI[i], m, g, D, sidx, R, lbl, \
							m, S[i], D, WI[i], R, wl, APATH[k], sw, (AOK[k] ? "" : "gone"), act, wtag
					} else
						printf "%s:%s\t%s%s%s%s%-2s%s %s %s%s%s  %s\t%s%s  %s%s%s  %s  %s  %s %s  %s\n", \
							S[i], WI[i], m, g, ind, D, WI[i], R, sprintf("%s%-18s%s", wc, wl, R), pc, wp, R, act, \
							m, S[i], D, WI[i], R, wl, APATH[k], sw, (AOK[k] ? "" : "gone"), act
				}
				if (NP[i] > 1 && index(expanded, " " S[i] ":" WI[i] " ") > 0) {
					pk = (S[i] ":" WI[i] "." PI[i]) in PPARK
					g = (ST[i] == "idle") ? Y "✱ " R : (ST[i] == "busy") ? D "◐ " R : pk ? PC "○ " R : "  "
					sw = (ST[i] == "idle") ? "waiting" : (ST[i] == "busy") ? "working" : pk ? "parked" : ""
					pp = shortp(relp(P[i], S[i], !OK[i]), 46)
					pc = OK[i] ? D : RD
					m = (S[i] ":" WI[i] "." PI[i] == orig) ? MARK : GAP
					printf "%s:%s.%s\t%s%s    %s%-2s%s %-17s%s%s%s\t%s%s  %s%s.%s%s  %s  %s  %s %s\n", \
						S[i], WI[i], PI[i], m, g, (pk ? PC : D), PI[i], R, "", pc, pp, R, \
						m, S[i], D, WI[i], PI[i], R, wl, P[i], sw, (OK[i] ? "" : "gone")
				}
			}
			}
		}'
}

# ---------------------------------------------------------------- header mode
# Called through transform-header after every reload.
if [ "${1:-}" = "--header" ]; then
	picker_header
	exit 0
fi

# ------------------------------------------------------------------- tab mode
# Called from ⇥ (down) and ⇧⇥ (up). Steps to the next tab, wrapping at the
# ends. The cursor goes to the origin if it is in the new tab, else the top.
if [ "${1:-}" = "--tab" ]; then
	dir=${2:-down}
	: >"$PICKER_ARM" 2>/dev/null || true
	tabs=$(tab_list)
	cur=$(current_tab "$PICKER_TAB")
	next=$(printf '%s\n' "$tabs" | neighbour "$dir" "$cur")
	if [ -z "$next" ]; then
		if [ "$dir" = down ]; then next=$(printf '%s\n' "$tabs" | head -1); else next=$(printf '%s\n' "$tabs" | tail -1); fi
	fi
	printf '%s\n' "$next" >"$PICKER_TAB"
	# a tab that needs a different popup size reopens it; same size reloads in place
	build_rows "$(cat "$PICKER_ORIGFILE")" "$PICKER_EXPAND" "$PICKER_PFX" "$PICKER_FOLDSESS" "$PICKER_TAB" >"$PICKER_ROWS.next"
	read -r curw curh client <"$PICKER_SIZE"
	if [ "$(popup_geometry "$PICKER_ROWS.next" "$client")" != "$curw $curh" ]; then
		printf 'tab\t%s\n' "$(cat "$PICKER_ORIGFILE")" >"$PICKER_REOPEN"
		rm -f "$PICKER_ROWS.next"
		echo accept-or-print-query
	else
		rm -f "$PICKER_ROWS.next"
		reload_at "$(cat "$PICKER_ORIGFILE")"
	fi
	exit 0
fi

# -------------------------------------------------------- default group mode
# Run by the session-created hook agents.tmux sets when @agents-default-group
# is on. Puts session $2 in that group unless it already has one (^N from a
# named tab sets its own, and a restored session keeps what it had). That one
# still needs a sync: its label is in the file, but the new session has no
# @agents-group yet, and the bar would fall back to "all".
if [ "${1:-}" = "--default-group" ]; then
	def=$(opt @agents-default-group '')
	[ -n "$def" ] && [ -n "${2:-}" ] || exit 0
	if awk -F'\t' -v s="$2" '$1 == s { found = 1 } END { exit !found }' "$GROUPS_FILE" 2>/dev/null; then
		[ "$(opt @agents-session-bar off)" = on ] && sync_groups
		exit 0
	fi
	set_group "$2" "$def"
	exit 0
fi

# ---------------------------------------------------------- sync groups mode
# Run by agents.tmux on load when the session bar is on.
if [ "${1:-}" = "--sync-groups" ]; then
	sync_groups
	exit 0
fi

# --------------------------------------------------------------- resize mode
# Run by the client-resized hook the driver sets while the picker is open.
# $2 = the client that resized, $3 = the picker's state dir. Asks fzf, over
# its --listen socket, to exit so the driver reopens the popup at the new size.
if [ "${1:-}" = "--resized" ]; then
	rclient=${2:-} rdir=${3:-}
	[ -n "$rclient" ] && [ -f "$rdir/size" ] || exit 0
	read -r _ _ client <"$rdir/size"
	[ "$client" = "$rclient" ] || exit 0
	printf 'resize\t\n' >"$rdir/reopen"
	curl -s --unix-socket "$rdir/fzf.sock" http -d accept-or-print-query >/dev/null 2>&1 || true
	exit 0
fi

# ----------------------------------------------------------------- label mode
# Called from ^G and esc. Nothing being labelled: start labelling the session
# under the cursor. The query stops filtering and is prefilled with its
# group, so ⏎ (--setgroup) reads it as the name. Already labelling: cancel.
if [ "${1:-}" = "--label" ]; then
	target=${2:-}
	: >"$PICKER_ARM" 2>/dev/null || true
	if [ -s "$PICKER_LABEL" ]; then
		: >"$PICKER_LABEL"
		printf 'enable-search+clear-query+change-prompt(%s)' "$(picker_prompt)"
		exit 0
	fi
	[ -z "$target" ] && exit 0
	sess=${target%%:*}
	printf '%s\n' "$sess" >"$PICKER_LABEL"
	cur=$(session_groups | awk -F'\t' -v s="$sess" '$1 == s { print $2 }')
	printf 'disable-search+change-with-nth(2)+change-query(%s)+change-prompt(%s)' "$cur" "$(picker_prompt)"
	exit 0
fi

# -------------------------------------------------------------- setgroup mode
# Called from ⏎ while labelling. The query is the group, empty clears it.
# The tab stays put, so labelling the "other" tab empties it row by row.
if [ "${1:-}" = "--setgroup" ]; then
	sess=$(cat "$PICKER_LABEL" 2>/dev/null || true)
	: >"$PICKER_LABEL"
	name=$(printf '%s' "${FZF_QUERY:-}" | tr -d '\t' | sed 's/^ *//; s/ *$//')
	case $name in
		-|'*')
			printf '%s\n' "$sess" >"$PICKER_LABEL"
			printf 'change-prompt(%s is reserved, pick another name> )' "$name"
			exit 0
			;;
	esac
	[ -n "$sess" ] && set_group "$sess" "$name"
	printf 'enable-search+clear-query+'
	reload_at "$sess"
	exit 0
fi

# --------------------------------------------------------------- toggle mode
# Called from the right/left bindings inside fzf. Folds or unfolds the window
# (or session) under the cursor, rewrites the rows file, and prints the fzf
# actions that swap the list in and put the cursor back where it was.
# Everything it needs beyond the target comes from the environment fzf
# inherited.
if [ "${1:-}" = "--toggle" ]; then
	target=${2:-} dir=${3:-expand}
	expandfile=$PICKER_EXPAND rowsfile=$PICKER_ROWS foldfile=$PICKER_FOLDSESS

	: >"$PICKER_ARM" 2>/dev/null || true

	case $target in
		*.*) kind=pane key=${target%.*} ;;    # a pane row folds its parent window
		*:*) kind=window key=$target ;;
		*)   kind=session key=$target ;;      # a folded session header, landed on directly
	esac

	# A window with nothing of its own left to close (never had panes, or
	# already collapsed) bubbles a left-press up to fold its whole session,
	# rather than sitting there as a no-op.
	if [ "$kind" = window ] && [ "$dir" = collapse ]; then
		case " $(tr '\n' ' ' <"$expandfile" 2>/dev/null) " in
			*" $key "*) open=1 ;;
			*) open=0 ;;
		esac
		if [ "$open" = 0 ] && cut -f1 "$rowsfile" 2>/dev/null | grep -qxF -- "${key%%:*}"; then
			kind=session key=${key%%:*}
		fi
	fi

	if [ "$kind" = session ]; then
		current=$(grep -vxF -- "$key" "$foldfile" 2>/dev/null || true)
		printf '%s\n' "$current" | grep -v '^$' >"$foldfile.tmp" 2>/dev/null || true
		[ "$dir" = collapse ] && printf '%s\n' "$key" >>"$foldfile.tmp"
		mv "$foldfile.tmp" "$foldfile"
		anchor=$key
	else
		current=$(grep -vxF -- "$key" "$expandfile" 2>/dev/null || true)
		if [ "$dir" = expand ]; then
			printf '%s\n' "$current" | grep -v '^$' >"$expandfile.tmp" 2>/dev/null || true
			printf '%s\n' "$key" >>"$expandfile.tmp"
			anchor=$target
		else
			printf '%s\n' "$current" | grep -v '^$' >"$expandfile.tmp" 2>/dev/null || true
			anchor=$key
		fi
		mv "$expandfile.tmp" "$expandfile"
	fi

	reload_at "$anchor"
	exit 0
fi

# ------------------------------------------------------------------ nav mode
# Called from up/down. Any move disarms a pending kill and resets the prompt
# it had turned into a confirmation. Session headers are stepped over, unless
# folded, in which case the header is the only row standing in for the
# session and is a stop.
if [ "${1:-}" = "--nav" ]; then
	dir=$2 target=${3:-} label=${4:-}
	: >"$PICKER_ARM" 2>/dev/null || true
	case $target in
		*:*) skip="" ;;
		*) case $label in *▸*) skip="" ;; *) skip="$dir+" ;; esac ;;
	esac
	printf '%schange-prompt(%s)' "$skip" "$(picker_prompt)"
	exit 0
fi

# ----------------------------------------------------------------- kill mode
# Called from ^X. First press on a row arms it and turns the prompt into a
# confirmation; second press on that same row kills it for real. Any other
# key disarms (the toggle/nav bindings clear PICKER_ARM themselves), so a
# stale arm from long ago can never fire on a row only revisited later.
if [ "${1:-}" = "--kill" ]; then
	target=${2:-}
	rowsfile=$PICKER_ROWS foldfile=$PICKER_FOLDSESS armfile=$PICKER_ARM

	[ -z "$target" ] && exit 0

	armed=$(cat "$armfile" 2>/dev/null || true)
	if [ "$armed" != "$target" ]; then
		printf '%s\n' "$target" >"$armfile"
		printf 'change-prompt(kill %s? ^X again to confirm> )' "$target"
		exit 0
	fi
	: >"$armfile"

	# a grab on what is about to die would point at nothing
	grab=$(cat "$PICKER_GRAB" 2>/dev/null || true)
	case "$grab" in
		"$target"|"$target".*|"$target":*) : >"$PICKER_GRAB" ;;
	esac

	case $target in
		*.*) tmux kill-pane -t "$target" 2>/dev/null ;;
		*:*) tmux kill-window -t "$target" 2>/dev/null ;;
		*)   tmux kill-session -t "$target" 2>/dev/null ;;
	esac

	# the killed row is gone: row_of falls back to its window, then its session
	reload_at "$target"
	exit 0
fi

# ----------------------------------------------------------------- down mode
# Called from ^D. Stops the running stack(s) of the session under the
# cursor, with the same two-press arm as ^X. The stop runs through tmux
# run-shell -b, so closing the picker does not cut it short, and the session
# shows ◇ until a refresh no longer finds the stack running.
if [ "${1:-}" = "--down" ]; then
	target=${2:-}
	[ -z "$target" ] && exit 0
	sess=${target%%:*}
	stacks=$(session_stacks "$sess")
	if [ -z "$stacks" ]; then
		: >"$PICKER_ARM"
		printf 'change-prompt(no running stack in %s> )' "$sess"
		exit 0
	fi
	names=$(printf '%s\n' "$stacks" | cut -f1 | paste -sd ' ' -)
	if [ "$(cat "$PICKER_ARM" 2>/dev/null)" != "down $sess" ]; then
		printf 'down %s\n' "$sess" >"$PICKER_ARM"
		printf 'change-prompt(stop %s? ^D again to confirm> )' "$names"
		exit 0
	fi
	: >"$PICKER_ARM"
	while IFS=$'\t' read -r project wd; do
		printf '%s\n' "$project" >>"$RES_STOPPING"
		tmux run-shell -b "$(printf '%q ' "$DIR/resources.sh" down "$wd" "$project")"
	done <<<"$stacks"
	reload_at "$target"
	exit 0
fi

# ----------------------------------------------------------------- park mode
# Called from ^P. On an agent pane it parks it: two presses, like ^X, since
# it exits the agent. Parking leaves the resume command typed in the pane,
# so the conversation comes back later. On a parked pane one press resumes
# it. A window row means its active pane. Both run through tmux run-shell -b:
# a park waits for the agent to exit, which can take seconds.
if [ "${1:-}" = "--park" ]; then
	target=${2:-}
	[ -z "$target" ] && exit 0
	if [ -z "$(opt @agents-park-command '')" ]; then
		printf 'change-prompt(set @agents-park-command to park from here> )'
		exit 0
	fi
	case $target in *:*) ;; *) printf 'change-prompt(^P works on a window or pane> )'; exit 0 ;; esac
	pane=$(tmux display-message -p -t "$target" '#{session_name}:#{window_index}.#{pane_index}' 2>/dev/null)
	[ -z "$pane" ] && exit 0
	state=$("$DIR/agent-scan.sh" 2>/dev/null | awk -F'\t' -v t="$pane" '$1 == t { print $10; exit }')
	case $state in
		idle|busy)
			if [ "$(cat "$PICKER_ARM" 2>/dev/null)" != "park $pane" ]; then
				printf 'park %s\n' "$pane" >"$PICKER_ARM"
				printf 'change-prompt(park %s? exits the agent, keeps the resume typed. ^P again> )' "$pane"
				exit 0
			fi
			: >"$PICKER_ARM"
			tmux run-shell -b "$(printf '%q ' "$DIR/resources.sh" act park "$pane")"
			printf 'change-prompt(parking %s, tmux says when it is done> )' "$pane"
			;;
		*)
			: >"$PICKER_ARM"
			if awk -F'\t' -v t="$pane" '$1 == "P" && $2 == t { f = 1 } END { exit !f }' "$RES_CACHE" 2>/dev/null; then
				tmux run-shell -b "$(printf '%q ' "$DIR/resources.sh" act resume "$pane")"
				printf 'change-prompt(resuming %s> )' "$pane"
			else
				printf 'change-prompt(no agent and nothing parked in %s> )' "$pane"
			fi
			;;
	esac
	exit 0
fi

# ----------------------------------------------------------------- grab mode
# Called from ^V. Nothing grabbed: grab the window or pane under the cursor
# (a session header is not something you can pick up). Grabbed row again:
# let go. Any row of another session: drop it there, at the end.
if [ "${1:-}" = "--grab" ]; then
	target=${2:-}
	[ -z "$target" ] && exit 0
	: >"$PICKER_ARM" 2>/dev/null || true

	grab=$(cat "$PICKER_GRAB" 2>/dev/null || true)
	if [ -z "$grab" ]; then
		case $target in
			*:*) printf '%s\n' "$target" >"$PICKER_GRAB" ;;
		esac
		printf 'change-prompt(%s)' "$(picker_prompt)"
		exit 0
	fi
	if [ "$grab" = "$target" ]; then
		: >"$PICKER_GRAB"
		printf 'change-prompt(%s)' "$(picker_prompt)"
		exit 0
	fi
	dst=${target%%:*}
	if [ "$dst" = "${grab%%:*}" ]; then
		printf 'change-prompt(%s is already in %s ▸ pick another session> )' "$grab" "$dst"
		exit 0
	fi

	: >"$PICKER_GRAB"
	moved=$(do_move "$grab" "$dst")
	reload_at "${moved:-$target}"
	exit 0
fi

# ---------------------------------------------------------- new session mode
# Called from ^N. The query is the session name. Name taken: that session is
# the destination (or, with nothing grabbed, just where the cursor goes).
# Otherwise it is created, in the grabbed pane's directory or the cursor
# row's, and the grabbed window takes over its placeholder window.
if [ "${1:-}" = "--newsess" ]; then
	target=${2:-}
	: >"$PICKER_ARM" 2>/dev/null || true

	grab=$(cat "$PICKER_GRAB" 2>/dev/null || true)
	name=${FZF_QUERY:-}
	if [ -z "$name" ] && [ -n "$grab" ]; then
		# a window auto-named after an agent binary is a bare version: use
		# its directory instead, same as the tree does
		name=$(tmux display-message -p -t "$grab" '#{window_name}' 2>/dev/null || true)
		case $name in ''|[0-9]*.[0-9]*)
			name=$(basename "$(tmux display-message -p -t "$grab" '#{pane_current_path}' 2>/dev/null)") ;;
		esac
	fi
	if [ -z "$name" ]; then
		printf 'change-prompt(type a session name, then ^N> )'
		exit 0
	fi
	# tmux targets use . and : as separators, so they cannot be in a name
	name=$(printf '%s' "$name" | tr '.:' '--')

	if tmux has-session -t "=$name" 2>/dev/null; then
		if [ -n "$grab" ] && [ "${grab%%:*}" != "$name" ]; then
			: >"$PICKER_GRAB"
			moved=$(do_move "$grab" "$name")
		fi
		printf 'clear-query+'
		reload_at "${moved:-$name}"
		exit 0
	fi

	src=${grab:-$target}
	cwd=$(tmux display-message -p -t "$src" '#{pane_current_path}' 2>/dev/null || true)
	[ -d "$cwd" ] || cwd=$HOME
	placeholder=$(tmux new-session -d -s "$name" -c "$cwd" -P -F '#{session_name}:#{window_index}' 2>/dev/null)
	if [ -z "$placeholder" ]; then
		printf 'change-prompt(could not create %s> )' "$name"
		exit 0
	fi
	# a session made from inside a group's tab belongs to that group
	tab=$(current_tab "$PICKER_TAB")
	case $tab in -|'*') ;; *) set_group "$name" "$tab" ;; esac
	if [ -n "$grab" ]; then
		: >"$PICKER_GRAB"
		moved=$(do_move "$grab" "$placeholder" replace)
	else
		tmux switch-client -t "$placeholder" 2>/dev/null
	fi
	printf 'clear-query+'
	reload_at "${moved:-$placeholder}"
	exit 0
fi

# -------------------------------------------------------------- reorder mode
# Called from ^⇧↑ and ^⇧↓. A window swaps places with the neighbour above or
# below it in its session, a pane with its neighbour in the window. A session
# header, or the single row a one-window session is printed as, moves the
# whole session: @agents-session-order is rewritten from the order on screen
# with the two sessions swapped. At either edge nothing moves.
if [ "${1:-}" = "--reorder" ]; then
	dir=$2 target=${3:-}
	[ -z "$target" ] && exit 0
	: >"$PICKER_ARM" 2>/dev/null || true

	sess=${target%%:*}
	case $target in
		*.*) kind=pane ;;
		*:*) kind=window ;;
		*)   kind=session ;;
	esac
	# no header row means the session has one window and this row is it
	if [ "$kind" = window ] && ! cut -f1 "$PICKER_ROWS" 2>/dev/null | grep -qxF -- "$sess"; then
		kind=session
	fi

	case $kind in
		session)
			# the neighbour is whatever this tab shows next, but the order is
			# rewritten in full, so sessions in other tabs keep their places
			visible=$(cut -f1 "$PICKER_ROWS" | sed 's/[:.].*//' | awk '!seen[$0]++')
			other=$(printf '%s\n' "$visible" | neighbour "$dir" "$sess")
			if [ -z "$other" ]; then
				printf 'change-prompt(%s)' "$(picker_prompt)"
				exit 0
			fi
			order=$(tmux list-sessions -F '#{session_name}' | awk '{ print "\t" $0 }' | order_sessions | cut -f2)
			tmux set -g @agents-session-order "$(printf '%s\n' "$order" \
				| awk -v a="$sess" -v b="$other" '{ print ($0 == a) ? b : ($0 == b) ? a : $0 }' \
				| paste -sd ' ' -)"
			reload_at "$target"
			;;
		window)
			other=$(tmux list-windows -t "=$sess" -F '#{window_index}' 2>/dev/null | neighbour "$dir" "${target#*:}")
			if [ -z "$other" ]; then
				printf 'change-prompt(%s)' "$(picker_prompt)"
				exit 0
			fi
			follow_start
			tmux swap-window -d -s "$target" -t "$sess:$other" 2>/dev/null
			# the client sat on the moved window; keep it there at its new index
			tmux switch-client -t "$sess:$other" 2>/dev/null
			follow_end
			reload_at "$sess:$other"
			;;
		pane)
			win=${target%.*}
			other=$(tmux list-panes -t "$win" -F '#{pane_index}' 2>/dev/null | neighbour "$dir" "${target#*.}")
			if [ -z "$other" ]; then
				printf 'change-prompt(%s)' "$(picker_prompt)"
				exit 0
			fi
			follow_start
			tmux swap-pane -d -s "$target" -t "$win.$other" 2>/dev/null
			follow_end
			reload_at "$win.$other"
			;;
	esac
	exit 0
fi

# ---------------------------------------------------------------- picker mode
# Runs inside the popup. Reports back what the user did so the driver can
# either finish, restore, or reopen the popup somewhere else.
if [ "${1:-}" = "--pick" ]; then
	rowsfile=$2 resultfile=$3 anchor=$4 query=$5 expandfile=$6 origfile=$7 pfxfile=$8 foldfile=$9 armfile=${10} grabfile=${11} tabfile=${12} labelfile=${13} sizefile=${14} reopenfile=${15}

	# the modes that rerun from inside fzf need all of this
	export PICKER_SELF=$SELF PICKER_EXPAND=$expandfile PICKER_ROWS=$rowsfile PICKER_ORIGFILE=$origfile PICKER_PFX=$pfxfile PICKER_FOLDSESS=$foldfile PICKER_ARM=$armfile PICKER_GRAB=$grabfile PICKER_TAB=$tabfile PICKER_LABEL=$labelfile PICKER_SIZE=$sizefile PICKER_REOPEN=$reopenfile

	# a reopened popup starts with search on, so a label in progress cannot
	# survive a nudge
	: >"$labelfile"

	# the prefix every path shares is said once in the prompt instead of on
	# every row; a grab carried over from before a nudge shows there too
	prompt=$(picker_prompt)
	pos=$(row_of "$anchor")

	# Swapping the tree for flat searchable rows while you type needs
	# change-with-nth, which landed in fzf 0.70. On anything older, keep the
	# tree and let the query match the tree text only.
	flip=$(fzf --version | awk '{ split($1, v, "."); print (v[1] > 0 || v[2] >= 70) ? "yes" : "no" }')

	# a restored query means the flat view is already the right one to open with
	withnth=2
	[ "$flip" = yes ] && [ -n "$query" ] && withnth=3

	if [ "$flip" = yes ]; then
		# while labelling, the query is a group name and the tree stays put
		set -- --bind 'change:transform:[ -s "$PICKER_LABEL" ] && exit 0; [ -n "$FZF_QUERY" ] && echo "change-with-nth(3)" || echo "change-with-nth(2)"'
	else
		set --
	fi

	out=$(fzf \
		--ansi --reverse --sync --cycle --no-multi --info=inline \
		--listen="$(dirname "$sizefile")/fzf.sock" \
		--delimiter='\t' --with-nth=$withnth \
		--prompt="$prompt" \
		--header="$(picker_header)" \
		--query="$query" --print-query \
		--expect=shift-up,shift-down,shift-left,shift-right,alt-up,alt-down,alt-left,alt-right,ctrl-r \
		--bind "start:pos($pos)" \
		--bind 'focus:execute-silent(case {1} in *:*) tmux switch-client -t {1} ;; esac)' \
		--bind 'down:down+transform:"$PICKER_SELF" --nav down {1} {2}' \
		--bind 'up:up+transform:"$PICKER_SELF" --nav up {1} {2}' \
		--bind 'ctrl-t:transform:: > "$PICKER_ARM" 2>/dev/null; [ "$FZF_QUERY" = waiting ] && echo clear-query || echo "change-query(waiting)"' \
		--bind 'right:transform:[ -n "$FZF_QUERY" ] && echo forward-char || "$PICKER_SELF" --toggle {1} expand' \
		--bind 'left:transform:[ -n "$FZF_QUERY" ] && echo backward-char || "$PICKER_SELF" --toggle {1} collapse' \
		--bind 'ctrl-x:transform:"$PICKER_SELF" --kill {1}' \
		--bind 'ctrl-d:transform:"$PICKER_SELF" --down {1}' \
		--bind 'ctrl-p:transform:"$PICKER_SELF" --park {1}' \
		--bind 'ctrl-v:transform:"$PICKER_SELF" --grab {1}' \
		--bind 'ctrl-n:transform:"$PICKER_SELF" --newsess {1}' \
		--bind 'ctrl-shift-up:transform:"$PICKER_SELF" --reorder up {1}' \
		--bind 'ctrl-shift-down:transform:"$PICKER_SELF" --reorder down {1}' \
		--bind 'tab:transform:"$PICKER_SELF" --tab down' \
		--bind 'btab:transform:"$PICKER_SELF" --tab up' \
		--bind 'ctrl-g:transform:"$PICKER_SELF" --label {1}' \
		--bind 'enter:transform:[ -s "$PICKER_LABEL" ] && "$PICKER_SELF" --setgroup || echo accept' \
		--bind 'esc:transform:[ -s "$PICKER_LABEL" ] && "$PICKER_SELF" --label || echo abort' \
		"$@" \
		< "$rowsfile")
	rc=$?

	q=$(printf '%s' "$out" | sed -n 1p)
	key=$(printf '%s' "$out" | sed -n 2p)
	sel=$(printf '%s' "$out" | sed -n 3p | cut -f1)

	if [ -s "$reopenfile" ]; then
		# a tab or resize asked for a new popup size; keep the query, land on
		# the anchor it named, else the row the cursor was on
		IFS=$'\t' read -r why ranchor <"$reopenfile"
		: >"$reopenfile"
		printf 'move\t%s\t%s\t%s\n' "${ranchor:-$sel}" "$q" "$why" >"$resultfile"
	elif [ $rc -ne 0 ]; then
		printf 'cancel\n' >"$resultfile"
	elif [ -n "$key" ]; then
		printf 'move\t%s\t%s\t%s\n' "$sel" "$q" "$key" >"$resultfile"
	else
		printf 'stay\n' >"$resultfile"
	fi
	exit 0
fi

# --------------------------------------------------------------- driver mode
# Runs outside the popup, because -x/-y/-w/-h are ignored on a popup that is
# already open.
orig=$(tmux display-message -p '#{session_name}:#{window_index}.#{pane_index}')
client=$(tmux display-message -p '#{client_tty}')

tmp=$(mktemp -d)
sizefile=$tmp/size reopenfile=$tmp/reopen
: >"$reopenfile"
# reopen at the new size when this client resizes; the hook is per picker
# (indexed by pid) so two pickers on two clients do not clobber each other
tmux set-hook -g "client-resized[$$]" "run-shell -b \"$(printf '%q' "$SELF") --resized '#{client_tty}' $tmp\""
trap 'tmux set-hook -gu "client-resized[$$]"; rm -rf "$tmp"' EXIT
rowsfile=$tmp/rows resultfile=$tmp/result expandfile=$tmp/expanded pfxfile=$tmp/prefix foldfile=$FOLDS_FILE armfile=$tmp/armed grabfile=$tmp/grabbed origfile=$tmp/origin tabfile=$tmp/tab labelfile=$tmp/label
# open on the origin session's group; unlabelled opens on "all", or on
# "other" when the all tab is hidden
session_groups | awk -F'\t' -v s="${orig%%:*}" -v all="$(opt @agents-all-tab on)" '
	$1 == s { if ($2 != "") print $2; else if (all != "on") print "-" }' >"$tabfile"
: >"$labelfile"    # no session being labelled
PICKER_TAB=$tabfile # picker_header reads it, to size the popup
PICKER_SIZE=$sizefile
# start a refresh now if the cache is stale, so the next reload shows it
"$DIR/resources.sh" kick >/dev/null 2>&1
: >"$expandfile"   # every window starts folded
# session folds persist; drop names of sessions that no longer exist, so a
# new session reusing one does not open folded
mkdir -p "$(dirname "$foldfile")"
touch "$foldfile"
tmux list-sessions -F '#{session_name}' 2>/dev/null \
	| awk 'NR == FNR { live[$0] = 1; next } $0 in live' - "$foldfile" >"$foldfile.tmp" \
	&& mv "$foldfile.tmp" "$foldfile"
: >"$armfile"      # nothing armed to kill
: >"$grabfile"     # nothing grabbed to move
# a file, not a value: a move can change the origin's address mid-picker
printf '%s\n' "$orig" >"$origfile"

# Popup position in terminal cells rather than snapped to a grid, so a press
# nudges it instead of throwing it across the screen. -1 means "not placed
# yet", which centres it on the first open. Cells are about twice as tall as
# they are wide, so a half step vertically covers the same visual distance.
hstep=$(opt @agents-move-step 4)
vstep=$((hstep / 2))
[ "$vstep" -lt 1 ] && vstep=1
px=-1 py=-1
placed=0 # set by the first nudge; until then a reopen re-centres
anchor=$orig
query=""
reuse=0

while true; do
	# A move reopens the popup, and rescanning every pane in that gap is what
	# you would feel as lag while nudging it around. The rows cannot have
	# changed from moving, so reuse them.
	[ "$reuse" = 1 ] || build_rows "$(cat "$origfile")" "$expandfile" "$pfxfile" "$foldfile" "$tabfile" >"$rowsfile"
	reuse=0

	read -r cw ch < <(tmux display-message -p -t "$client" '#{client_width} #{client_height}')
	read -r w h < <(popup_geometry "$rowsfile" "$client")
	printf '%s %s %s\n' "$w" "$h" "$client" >"$sizefile"

	# -x is the left column, -y the BOTTOM row, both zero based against the
	# client. Keep the bottom clear of the status line.
	maxx=$((cw - w)); [ "$maxx" -lt 0 ] && maxx=0
	miny=$h; maxy=$((ch - 1)); [ "$maxy" -lt "$miny" ] && maxy=$miny

	[ "$px" -lt 0 ] && px=$(((cw - w) / 2))
	[ "$py" -lt 0 ] && py=$(((ch - h) / 2 + h - 1))

	[ "$px" -gt "$maxx" ] && px=$maxx
	[ "$px" -lt 0 ] && px=0
	[ "$py" -gt "$maxy" ] && py=$maxy
	[ "$py" -lt "$miny" ] && py=$miny
	x=$px y=$py

	# stale result + a popup that refuses to open would loop forever
	: >"$resultfile"
	tmux display-popup -E -c "$client" -w "$w" -h "$h" -x "$x" -y "$y" -T " jump " \
		"$SELF --pick $rowsfile $resultfile $(printf '%q' "$anchor") $(printf '%q' "$query") $expandfile $origfile $pfxfile $foldfile $armfile $grabfile $tabfile $labelfile $sizefile $reopenfile" || break

	action=$(cut -f1 "$resultfile" 2>/dev/null)
	case "$action" in
		move)
			anchor=$(cut -f2 "$resultfile")
			query=$(cut -f3 "$resultfile")
			reuse=1
			# clamped on the next pass, once the new size is known
			case $(cut -f4 "$resultfile") in
				# ^R shows or hides the details (resources line, key help,
				# legend). It goes through a reopen like a nudge, because the
				# header changes height and an open popup cannot be resized.
				ctrl-r)
					if [ "$(opt @agents-picker-details off)" = on ]; then
						tmux set -g @agents-picker-details off
					else
						tmux set -g @agents-picker-details on
						"$DIR/resources.sh" kick >/dev/null 2>&1
					fi
					;;
				# the tab changed, so the rows have to be rebuilt for it
				tab)     reuse=0 ;;
				resize)  ;;
				*-up)    py=$((py - vstep)); placed=1 ;;
				*-down)  py=$((py + vstep)); placed=1 ;;
				*-left)  px=$((px - hstep)); placed=1 ;;
				*-right) px=$((px + hstep)); placed=1 ;;
			esac
			# a size change on a popup you never moved keeps it centred
			[ "$placed" = 0 ] && px=-1 py=-1
			;;
		cancel)
			tmux switch-client -t "$(cat "$origfile")"
			break
			;;
		*)
			break
			;;
	esac
done
