#!/usr/bin/env bash
# The only place that decides what a pane is and what state it is in.
# Everything else in this plugin reads this.
#
# Detection: an agent pane is one whose pane_current_command matches
# @agents-command-pattern. Claude Code up to 2.1.355 execs a version-named
# binary and reports a bare version like 2.1.233; from 2.1.356 it reports
# `claude`. The default matches both. State comes from the terminal
# title: it starts with @agents-idle-glyph while the agent waits on you, and
# with something else (an animated spinner) while it works.
#
# tmux's own window_activity is useless for "how long has this been idle":
# a live Claude Code pane keeps writing to its pty (cursor blink, title
# refresh) even while idle, so it reads as "now" almost always. Instead this
# tracks, in a small state file, the last time each pane's own idle/busy/none
# state actually changed, and that is what gets reported as its activity.
#
# Output is one tab separated row per pane:
#   1 target        session:window.pane
#   2 session
#   3 window index
#   4 window name
#   5 pane index
#   6 panes in that window
#   7 pane active     1 | 0
#   8 cwd
#   9 cwd exists      1 | 0
#  10 state           idle | busy | none
#  11 pane title
#  12 activity epoch  unix time the pane's state last changed
set -uo pipefail

DIR=$(cd "$(dirname "$0")" && pwd)
. "$DIR/helpers.sh"

pattern=$(opt @agents-command-pattern '^([0-9]+(\.[0-9]+)+|claude)$')
glyph=$(opt @agents-idle-glyph '✳')

dir=${TMPDIR:-/tmp}
statefile=$dir/tmux-agents-scan.state
now=$(date +%s)
tmpscan=$(mktemp "$dir/tmux-agents-scan-cur.XXXXXX")
newstate=$(mktemp "$dir/tmux-agents-scan-state.XXXXXX")
trap 'rm -f "$tmpscan" "$newstate"' EXIT

tmux list-panes -a -F \
	'#{session_name}	#{window_index}	#{window_name}	#{pane_index}	#{pane_current_command}	#{window_panes}	#{pane_active}	#{pane_current_path}	#{pane_title}' \
	| while IFS=$'\t' read -r s wi wn pi cmd np active cwd title; do
		# a test builtin per pane, rather than a fork
		if [ -d "$cwd" ]; then ok=1; else ok=0; fi
		printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
			"$s" "$wi" "$wn" "$pi" "$cmd" "$np" "$active" "$cwd" "$ok" "$title"
	done >"$tmpscan"

[ -f "$statefile" ] || : >"$statefile"

# first file read is the previous scan's state (target, state, epoch), kept
# only in memory; the second is this scan, which is what gets printed.
# FILENAME, not FNR==NR: an empty state file (first run ever) breaks that
# trick, since FNR and NR then stay in lockstep straight through the scan too
awk -F'\t' -v pat="$pattern" -v glyph="$glyph" -v now="$now" -v newstate="$newstate" -v statefile="$statefile" '
	FILENAME == statefile { prevstate[$1] = $2; prevepoch[$1] = $3; next }
	{
		state = "none"
		if ($5 ~ pat) state = (index($10, glyph) == 1) ? "idle" : "busy"
		target = $1 ":" $2 "." $4
		epoch = (target in prevepoch && prevstate[target] == state) ? prevepoch[target] : now
		print target "\t" state "\t" epoch > newstate
		printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", \
			target, $1, $2, $3, $4, $6, $7, $8, $9, state, $10, epoch
	}' "$statefile" "$tmpscan"

mv "$newstate" "$statefile"
