#!/usr/bin/env bash
# Machine resources and running compose stacks, for the picker.
#
# Collecting them is cheap locally (~0.1 s) but anything that goes over ssh or
# asks a stuck docker daemon can take seconds, and the picker must not wait on
# that. So nothing reads them live: `refresh` writes a cache, the picker and
# the watcher only `kick` it into the background, and the picker renders
# whatever the cache holds, with its age once it is stale.
#
#   resources.sh refresh            collect now. One at a time: a second
#                                   caller while one runs just returns.
#   resources.sh kick [AGE]         refresh in the background if the cache is
#                                   older than AGE seconds (default 15)
#   resources.sh down DIR PROJECT   stop one stack with @agents-stack-down-command,
#                                   run in DIR, then refresh. Meant for
#                                   `tmux run-shell -b`, so it outlives the picker.
#   resources.sh act park|resume TARGET
#                                   park an agent pane or resume a parked one with
#                                   @agents-park-command / @agents-resume-command
#                                   (AGENTS_TARGET set), report it, then refresh.
#                                   Also for `tmux run-shell -b`.
#
# Options:
#   @agents-resources-command    shell command whose output becomes the header
#                                line, lines joined. Empty (default) hides it.
#   @agents-stacks               on: find running compose stacks (off)
#   @agents-stack-down-command   what ^D runs in the stack's directory, with
#                                AGENTS_STACK_PROJECT and AGENTS_STACK_DIR set
#                                (default: docker compose -p "$AGENTS_STACK_PROJECT" down)
#   @agents-parked-command       prints the targets (session:window.pane) of
#                                parked panes, one per line. Empty leaves only
#                                the screen check in refresh.
#   @agents-park-command         what ^P runs on an agent pane. Empty disables
#                                ^P, resuming included.
#   @agents-resume-command       what ^P runs on a parked pane
#
# Cache lines, tab separated:
#   T  epoch of the refresh
#   R  resources line
#   P  target of a parked pane (counts only while no agent runs in it)
#   S  project  working dir  containers
set -uo pipefail

DIR=$(cd "$(dirname "$0")" && pwd)
. "$DIR/helpers.sh"

CACHE=${TMPDIR:-/tmp}/tmux-agents-resources
LOCK=$CACHE.lock
STOPPING=$CACHE.stopping

# macOS ships no timeout(1); perl's alarm does the same job everywhere
bounded() { # $1 seconds, rest the command
	local s=$1
	shift
	perl -e 'alarm shift; exec @ARGV' "$s" "$@"
}

mtime() { stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null || echo 0; }

refresh() {
	if ! mkdir "$LOCK" 2>/dev/null; then
		# a refresh killed halfway leaves its lock behind; past a minute it is dead
		[ $(($(date +%s) - $(mtime "$LOCK"))) -gt 60 ] || return 0
		rmdir "$LOCK" 2>/dev/null
		mkdir "$LOCK" 2>/dev/null || return 0
	fi
	trap 'rmdir "$LOCK" 2>/dev/null' EXIT

	local cmd stacks parked line="" tmp=$CACHE.$$
	cmd=$(opt @agents-resources-command '')
	stacks=$(opt @agents-stacks off)
	{
		printf 'T\t%s\n' "$(date +%s)"
		if [ -n "$cmd" ]; then
			# A memgate verdict line is long ("memgate laptop: ok free=82% (19.7GB)
			# pressure=normal sessions=10/20"); it is cut to "laptop ok 82% 10/20",
			# with the pressure only when it is not normal. Other lines pass as-is.
			line=$(bounded 10 sh -c "$cmd" 2>/dev/null | awk '
				/^memgate [^ ]+: / {
					host = $2; sub(/:$/, "", host); f = s = p = ""
					for (i = 4; i <= NF; i++) {
						if ($i ~ /^free=/) f = substr($i, 6)
						else if ($i ~ /^sessions=/) s = substr($i, 10)
						else if ($i ~ /^pressure=/) p = substr($i, 10)
					}
					out = host " " $3 (f != "" ? " " f : "") (s != "" ? " " s : "") (p != "" && p != "normal" ? " pressure:" p : "")
					printf "%s%s", (n++ ? " · " : ""), out
					next
				}
				NF { printf "%s%s", (n++ ? " · " : ""), $0 }')
			printf 'R\t%s\n' "${line:-unavailable}"
		fi
		parked=$(opt @agents-parked-command '')
		if [ -n "$parked" ]; then
			bounded 3 sh -c "$parked" 2>/dev/null | awk 'NF { print "P\t" $1 }'
		fi
		# A shell with `--resume <session id>` on its visible screen is parked
		# too, listed or not: a staged resume command (park, a resurrect
		# restore) or the one Claude prints when it exits. The list can lose
		# rows of panes that are still parked. -J joins wrapped lines.
		tmux list-panes -a -F '#{session_name}:#{window_index}.#{pane_index}	#{pane_current_command}' 2>/dev/null \
			| while IFS=$'\t' read -r t c; do
				case $c in zsh | -zsh | bash | -bash | sh | fish) ;; *) continue ;; esac
				tmux capture-pane -pJ -t "$t" 2>/dev/null \
					| grep -Eq -- '--resume +[0-9a-f]+-[0-9a-f-]+' \
					&& printf 'P\t%s\n' "$t"
			done
		if [ "$stacks" = on ]; then
			bounded 5 docker ps --format '{{.Label "com.docker.compose.project"}}	{{.Label "com.docker.compose.project.working_dir"}}' 2>/dev/null \
				| awk -F'\t' '$1 != "" { n[$1 "\t" $2]++ } END { for (k in n) printf "S\t%s\t%d\n", k, n[k] }'
		fi
	} >"$tmp" && mv "$tmp" "$CACHE"
	mark_parked

	# a stack is "stopping" until a refresh no longer finds it running
	if [ -s "$STOPPING" ]; then
		awk -F'\t' 'FILENAME == ARGV[1] { if ($1 == "S") live[$2] = 1; next } live[$0]' \
			"$CACHE" "$STOPPING" >"$STOPPING.tmp" 2>/dev/null
		mv "$STOPPING.tmp" "$STOPPING"
	fi
}

# Status formats cannot read the cache, so the parked state goes into
# @agents-window-parked on each window and @agents-session-parked on each
# session: "all" when it has parked panes and no live agent, "some" when it
# has both, unset otherwise. Two names, since a format looking up an unset
# window option falls back to the session one. Parked
# means what the picker means: listed in the cache and no agent in the pane.
# One source-file call, so a refresh is one tmux client, not one per window.
mark_parked() {
	local cmds=$CACHE.marks.$$
	"$DIR/agent-scan.sh" 2>/dev/null | awk -F'\t' -v cache="$CACHE" '
		BEGIN { while ((getline l < cache) > 0) { split(l, a, "\t"); if (a[1] == "P") P[a[2]] = 1 } }
		function v(p, l) { return p ? (l ? "some" : "all") : "" }
		# tmux config quoting: a double quoted target, with " and \ escaped.
		# A bare "=name" does not resolve as a session there, "=name:" does.
		function q(s) { gsub(/[\\"]/, "\\\\&", s); return "\"" s "\"" }
		{
			w = $2 ":" $3; W[w] = 1; S[$2] = 1
			if ($10 != "none") { WL[w]++; SL[$2]++ }
			else if ($1 in P) { WP[w]++; SP[$2]++ }
		}
		END {
			for (w in W) printf "set -w%s -t %s @agents-window-parked %s\n", (WP[w] ? "" : "u"), q("=" w), (WP[w] ? v(WP[w], WL[w]) : "")
			for (s in S) printf "set%s -t %s @agents-session-parked %s\n", (SP[s] ? "" : " -u"), q("=" s ":"), (SP[s] ? v(SP[s], SL[s]) : "")
		}' >"$cmds"
	[ -s "$cmds" ] && tmux source-file "$cmds" 2>/dev/null
	rm -f "$cmds"
}

# After an action, the cache has to show its effect. A refresh already in
# flight may have started before the action, so wait it out and run a new one.
refresh_after() {
	local i=0
	while [ -d "$LOCK" ] && [ $i -lt 20 ]; do sleep 0.5; i=$((i + 1)); done
	refresh
}

case ${1:-} in
	refresh)
		refresh
		;;
	act)
		verb=${2:-} target=${3:-}
		case $verb in
			park)   cmd=$(opt @agents-park-command '') ;;
			resume) cmd=$(opt @agents-resume-command '') ;;
			*)      exit 1 ;;
		esac
		[ -n "$cmd" ] && [ -n "$target" ] || exit 1
		out=$(AGENTS_TARGET=$target sh -c "$cmd" 2>&1)
		rc=$?
		last=$(printf '%s\n' "$out" | awk 'NF { l = $0 } END { print l }')
		if [ $rc -eq 0 ]; then
			tmux display-message "${last:-$target ${verb%e}ed}"
		else
			tmux display-message "$verb $target failed: ${last:-exit $rc}"
		fi
		refresh_after
		;;
	kick)
		age=${2:-15}
		[ -f "$CACHE" ] && [ $(($(date +%s) - $(mtime "$CACHE"))) -lt "$age" ] && exit 0
		nohup "$0" refresh </dev/null >/dev/null 2>&1 &
		;;
	down)
		wd=${2:-} project=${3:-}
		[ -n "$project" ] || exit 1
		cmd=$(opt @agents-stack-down-command 'docker compose -p "$AGENTS_STACK_PROJECT" down')
		if (cd "${wd:-$HOME}" 2>/dev/null || cd "$HOME"; AGENTS_STACK_PROJECT=$project AGENTS_STACK_DIR=$wd sh -c "$cmd") >/dev/null 2>&1; then
			tmux display-message "stack $project stopped"
		else
			tmux display-message "stack $project: down failed (exit $?)"
		fi
		refresh_after
		;;
	*)
		sed -n '2,/^set -uo/p' "$0" | grep '^#' | sed 's/^# \{0,1\}//'
		;;
esac
