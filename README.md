# tmux-agents

A tmux plugin for people running several coding agents at once.

I kept losing track of which pane was working and which one had finished and
was waiting for me. `choose-tree` shows you a list, but it cannot preview, and
it knows nothing about what is running inside a pane. This adds a jump picker
that switches the real window live as you move, reads each agent's state from
its terminal title, tells you when one goes idle, and cleans up the sessions
left behind when a worktree gets deleted.

It opens folded to the window level, because panes are usually too granular to
navigate by. Sessions are headers: they stay visible for grouping, but up and
down step straight over them so you move window to window.

```
~/code >
  0  api                2✱
  ✱   0  server
  ✱   1  migrations
  1  web                1✱
  ◐ ▸ 0  dev
● ✱   1  storybook          web/packages/ui
  2  notes  archive       notes-old
```

A session with a single window is printed as one line rather than a header and
a lone child, since the header would only repeat the row under it. That line
keeps the session indent, because it stands in for a session. `notes` above is
one of these.

Paths earn their place or they are not shown. The prefix every row shares moves
into the prompt, and a directory named after its own session is left blank,
because the header above it already said that. What is left is the part that
actually differs.

`→` unfolds a window into its panes, `←` folds it back:

```
  1  web                1✱
    ▾ 0  dev
  ◐     0
  ✱     1                    web/packages/ui
```

`✱` waits on you, `◐` is working, `○` is parked (see below), `▸` means the window has panes to unfold,
`●` is where you were when you opened the picker, and a red path means the
directory no longer exists. A missing directory is always shown, even when it
would otherwise be blanked as redundant, since that is the whole tell for a
session whose worktree was deleted. A folded window shows the state of whatever is
inside it, so nothing waiting is ever hidden behind a fold.

## Keys

| Key | What it does |
| --- | --- |
| `prefix + w` | Jump picker. Arrows preview live, `enter` stays, `esc` returns you. |
| `prefix + k` | Reap sessions whose directory was deleted. |
| `prefix + g` | Copy the pane's path, branch, address or title. |

Inside the picker:

| Key | What it does |
| --- | --- |
| up / down | Move window to window, stepping over the session headers |
| right / left | Unfold a window into its panes, or fold it back. With a query typed they move the text cursor instead. |
| type | Filter. Rows flatten so a window still matches its session name. |
| `^T` | Show only agents waiting on you |
| shift-arrows | Nudge the popup out of the way, to uncover what is behind it |
| `^X` | Kill the pane, window or session under the cursor. Press twice: the first arms it, the second kills. Moving the cursor disarms. |
| `^V` | Grab the window under the cursor, then `^V` on any row of another session drops it there. A pane row is broken out into its own window first. `^V` on the grabbed row lets go. |
| `^N` | Put the grabbed window in the session named by the query, creating it if needed. With nothing grabbed, it creates an empty session in the cursor row's directory and jumps there. Replaces fzf's default `^N` (down). |
| `^⇧↑` / `^⇧↓` | Move the window under the cursor up or down in its session. On a session header (or the single row a one-window session is printed as) it moves the session. On a pane row, the pane. |
| `⇥` / `⇧⇥` | Next or previous group tab. |
| `^D` | Stop the running stack of the session under the cursor. Press twice, like `^X`. Replaces fzf's default `^D` (delete-char). |
| `^R` | Show or hide the details: the resources line, the key help and the legend. |
| `^P` | Park the agent under the cursor (press twice), or resume a parked one (once). Replaces fzf's default `^P` (up). |
| `^G` | Put the session under the cursor in a group. The query becomes the group name, `⏎` sets it, an empty `⏎` clears it, `esc` cancels. Replaces fzf's default `^G` (abort). |
| `enter` | Keep where you landed |
| `esc` | Go back to the pane you started from |

The picker opens lean: the group tabs and a `^R keys` hint, nothing else
above the list. `^R` brings back the resources line, the keys grouped into
move/act/view columns and the legend, and the popup reopens at the height that
fits them. The choice is kept
in `@agents-picker-details`, so the picker opens the way you left it.

## Moving windows between sessions

I keep one session per worktree and a catch-all session that collects
windows I opened in a hurry. Sorting that out used to mean `move-window` with
addresses I had to look up first. Now it is a grab and a drop inside the
picker:

1. Land on the window, `^V`. The prompt turns into `moving work:4 ▸ …` and
   stays that way while you browse, fold, or nudge the popup.
2. Walk to any row of the destination session, `^V` again. The window goes to
   the end of that session. If it was the last window of its old session, that
   session is gone, same as tmux would do on its own.

For a session that does not exist yet, type the name in the query and press
`^N`. The session is created and the grabbed window becomes its first window.
With an empty query the name comes from the window (or its directory, when
the window is auto-named after an agent binary). If the name already exists,
`^N` behaves like a drop on that session.

`^N` with nothing grabbed creates an empty session in the directory of the row
under the cursor and jumps to it.

The `●` origin mark follows its pane, so `esc` still returns you to where you
started even if that pane just changed address.

## Reordering

`^⇧↑` and `^⇧↓` swap the row under the cursor with its neighbour. A window moves
within its session (`swap-window`, so the two indexes trade places). A pane
moves within its window. A session header moves the whole session, and so does
the single row a one-window session is printed as. At the top or bottom
nothing happens.

tmux has no session order. It lists sessions by name and that is it. So the
picker keeps its own in `@agents-session-order`: sessions named there come
first, in that order, then everything else by name. `^⇧↑`/`^⇧↓` on a session
rewrite it. It lives in the tmux server, so a restart loses it unless you set
it in `tmux.conf`:

```tmux
set -g @agents-session-order 'work api notes'
```

The origin mark and a grabbed window follow through a swap the same way they
follow a move.

## Groups

I run work and personal sessions on the same server, and one long list mixes
them. tmux has no session groups, so the picker keeps its own and shows one
group at a time as tabs:

```
 work   personal   other   all   ⇥ tab  ^G group
```

`^G` on any row of a session labels it. The query stops filtering and turns
into the group name, prefilled with the current one. Type `work`, `⏎`. An empty
`⏎` takes the session out of its group. A tab exists for every group with a
live session, plus `other` for unlabelled sessions and `all`.

The picker opens on the tab of the session you are in (`all` when that one is
unlabelled). `^N` puts a new session in the tab you are on. Filtering, `^T` and
reordering stay inside the tab, and a grabbed window survives a tab switch, so
you can drop it in a session of another group.

Labels live in `~/.local/state/tmux-agents/groups`, one `session<TAB>group`
per line, not in tmux, so they survive a server restart. A killed session keeps
its line, so a worktree session recreated under the same name lands back in
its group. The file is plain text to edit by hand.

## Resources and stacks

Before starting another stack or agent session I want to know the machine can
take it. The picker can show that in its first header line, from any command
you give it, and mark the sessions that have a docker compose stack running.
The line is one of the picker's details, hidden until `^R`:

```
laptop ok 82% 10/20 · server ok 79% 1/28 · nets 5/8 · 1 stack
```

```
  ▾ 3  api  1✱  ◆
```

`◆` means a compose stack runs in a directory one of the session's panes sits
in (matched on the `com.docker.compose.project.working_dir` label). `^D`
twice stops it with `@agents-stack-down-command`, run in that directory in the
background, so the picker does not block and closing it does not cut the stop
short. The session shows `◇` until the stack is gone.

None of this is collected while you wait. `scripts/resources.sh` writes a
cache in the background: the watcher refreshes it every 30 seconds and the
picker asks for a refresh when it is older than 15. The picker only reads the
cache, so a slow command (an ssh to another machine, a stuck docker daemon)
costs nothing at open time. A cache older than 45 seconds says its age. The
command gets 10 seconds, docker 5.

```tmux
set -g @agents-resources-command 'memgate check; echo "nets $(docker network ls -q --filter driver=bridge | wc -l | tr -d " ")/8"'
set -g @agents-stacks on
set -g @agents-stack-down-command 'make down'
```

`memgate` is my own memory guard, not part of this plugin: any command that
prints a few short lines works. The command's output lines are joined into one.
A memgate verdict line
(`memgate laptop: ok free=82% (19.7GB) pressure=normal sessions=10/20`) is cut
to `laptop ok 82% 10/20`, with `pressure:<level>` added only when it is not
normal. Other lines pass as they are. The words `warn` and `block` are
coloured.

## Parking agents

An agent I am done with for now still holds memory. Parking it exits the
agent but keeps the conversation one keypress away: the pane goes back to its
shell with the resume command already typed.

The picker does not park anything itself. It calls commands you configure, so
it works with whatever does the parking. Mine is a `park` script (not in this
repo) that sends `/exit`, waits for the shell, types
`cd <cwd> && claude --resume <id>` without Enter and records the pane for
tmux-resurrect:

```tmux
set -g @agents-parked-command 'cut -f1 ~/.local/share/tmux/resurrect/claude-sessions.tsv'
set -g @agents-park-command 'park "$AGENTS_TARGET"'
set -g @agents-resume-command 'park resume "$AGENTS_TARGET"'
```

### Parking and resuming with `^P`

| Cursor on | `^P` does |
| --- | --- |
| An agent pane | Arms the park. A second `^P` runs `@agents-park-command`. |
| A parked pane | Runs `@agents-resume-command` right away. |
| A folded window | Same, on its active pane. |
| A session | Nothing. Pick a window or a pane. |

Both commands run in the background, since a park waits for the agent to exit.
tmux shows the last line they print, or the failure.

The picker lets you park an agent that is still working. Refusing is up to the
park command. My script refuses when the agent is working, was active in the
last 10 minutes or has background processes, unless it gets `--force`. I have
`--force` in my own `@agents-park-command`, because the second `^P` is already
a confirmation. With it, `^P` twice on a working agent cuts its turn.

My script's resume only presses Enter in the pane. If Claude exited by itself,
its `--resume` line is printed on screen but not typed at the prompt, so Enter
does nothing. Copy the command and run it. If you typed something else at that
prompt, Enter runs that.

### What counts as parked

A pane is parked when no agent runs in it and one of these is true:

- `@agents-parked-command` lists it.
- It is at a shell (zsh, bash, sh or fish) and its visible screen shows
  `--resume <id>`. A park or a resurrect restore types that line, and Claude
  prints one when it exits.

The screen check is there because a list can lose panes that are still parked.
It runs even with `@agents-parked-command` empty. Both checks have blind spots:

- After a `clear`, or once the line scrolls off, only the list keeps the pane
  parked.
- Any shell showing a `--resume <id>` counts, even if it comes from a log or a
  grep.
- The list is trusted as is. The one above also holds panes with a live agent
  (ignored while the agent runs), so a pane whose agent is gone still shows as
  parked while its row is there.

The state is read in the background with the resources: every 30 s from the
watcher, when the picker opens if the last read is older than 15 s, and right
after a `^P`. A park run from a shell takes that long to show.

### In the picker

Parked rows are lavender with a `○`. A session sorts below the live ones when
it has parked panes and no agent waiting or working (plain shells do not
matter), keeping its place among the other parked sessions. A session with
several windows shows its parked count on the header (`2○`). A folded window
that mixes both shows `✱○` or `◐○`. Typing `parked` finds all of them.

### In the status bar

Each refresh sets `@agents-window-parked` on every window and
`@agents-session-parked` on every session:

| Value | Meaning |
| --- | --- |
| `all` | It has parked panes and no live agent. |
| `some` | It has both. |
| unset | No parked panes. |

The session bar moves `all` sessions out of the list and into a group at its
end, folded behind a button that counts them:

```
 ⌕ │ ▣ │ api │ web │ docs │ ○ 2 ▸ │
 ⌕ │ ▣ │ api │ web │ docs │ infra │ blog │ ○ 2 ◂ │
```

Click the button to unfold them (in lavender) and again to fold. Clicking a
session switches to it. The one you are in always stays in the main list, not
counted or painted. A `some` session gets no mark. Under 100 columns the
unfolded group replaces the live sessions, since both do not fit. Open or
folded is one state for every client (`@agents-parked-open`). It needs
`set -g mouse on`.

The windows line is yours, so add the marks there if you want them. This one
paints an `all` window lavender and only the index of a `some` one:

```tmux
set -g window-status-format ' #{?#{@agents-window-parked},#[fg=colour183],}#I:#[default]#{?#{==:#{@agents-window-parked},all},#[fg=colour183]#W#[default],#W} '
```

The current window uses `window-status-current-format`, so it stays unmarked
unless you change that one too.

### Things that do not know about parking

- `tm` reports a parked pane as `shell`. `tm send` and `tm run` type after the
  staged resume command and press Enter, so do not use them there.
- The reaper only looks at directories. It offers a parked session when all of
  its directories are gone.

## Install

With [TPM](https://github.com/tmux-plugins/tpm), add to `~/.tmux.conf`:

```tmux
set -g @plugin 'vfmatzkin/tmux-agents'
```

Then `prefix + I`. Without TPM, clone it and add:

```tmux
run-shell ~/path/to/tmux-agents/agents.tmux
```

## Options

Set these before the plugin line.

| Option | Default | Meaning |
| --- | --- | --- |
| `@agents-jump-key` | `w` | Picker key. `off` to skip the binding. |
| `@agents-reap-key` | `k` | Reaper key. `off` to skip. |
| `@agents-yank-key` | `g` | Copy menu key. `off` to skip. |
| `@agents-ignore-sessions` | empty | Space separated session names to hide from the picker and the watcher. |
| `@agents-session-order` | empty | Space separated session names, in the order the picker lists them. Unlisted sessions follow, by name. `^⇧↑`/`^⇧↓` on a session rewrite it. |
| `@agents-groups-file` | `~/.local/state/tmux-agents/groups` | Where session group labels are stored. Honours `$XDG_STATE_HOME`. |
| `@agents-all-tab` | `on` | Show the "all" tab. `off` hides it, and a picker opened from an unlabelled session starts on "other". |
| `@agents-session-bar` | `off` | `on` turns the status line into two: sessions on top, behind a badge naming the current session's group, then windows below. Only sessions in that group show (all of them when the current session has none), minus `@agents-ignore-sessions`. Click a session to switch. A rule separates the two lines (an overline on the bar when it is the lower line, an underline when it is the upper). Sets `status 2` and `status-format[0]`/`[1]`, and mirrors groups into a per-session `@agents-group` option. |
| `@agents-group-icons` | `work=▣` | Space separated `group=icon` pairs. The session bar badge shows the icon instead of the group name. |
| `@agents-session-bar-line` | `top` | `bottom` puts the session bar below the windows line. |
| `@agents-session-bar-bg` | `colour235` | Background of the session bar line. |
| `@agents-status-branch` | `on` | `off` leaves the git branch out of the status segment, keeping only the waiting count. |
| `@agents-default-group` | (empty) | Group new sessions join, through a `session-created` hook. A session that already has a group (`^N` from a named tab, a restored session) keeps it. Empty leaves new sessions in "other". |
| `@agents-folds-file` | `~/.local/state/tmux-agents/folded` | Which sessions are folded shut, kept across opens. Honours `$XDG_STATE_HOME`. |
| `@agents-resources-command` | empty | Shell command whose output is the picker's resources line. Empty hides the line. |
| `@agents-stacks` | `off` | Mark sessions with a running docker compose stack and enable `^D`. |
| `@agents-stack-down-command` | `docker compose -p "$AGENTS_STACK_PROJECT" down` | What `^D` runs, in the stack's directory, with `AGENTS_STACK_PROJECT` and `AGENTS_STACK_DIR` set. |
| `@agents-parked-command` | empty | Prints the `session:window.pane` targets of parked panes, one per line. Empty leaves only the [screen check](#what-counts-as-parked). |
| `@agents-park-command` | empty | What `^P` runs on an agent pane, with `AGENTS_TARGET` set. Empty disables `^P`, resuming included. |
| `@agents-resume-command` | empty | What `^P` runs on a parked pane, with `AGENTS_TARGET` set. |
| `@agents-notify` | `on` | Run the watcher that tells you when an agent goes idle. |
| `@agents-notify-command` | empty | Shell command that receives the message on stdin. Use it to reach your phone. |
| `@agents-notify-desktop` | `on` | Desktop notification through `osascript` on macOS. |
| `@agents-watch-interval` | `3` | Seconds between scans. |
| `@agents-watch-settle` | `3` | Scans a pane must stay idle before it counts. |
| `@agents-move-step` | `4` | Columns the popup moves per shift-arrow. Vertical steps are half this, since cells are about twice as tall as wide. |
| `@agents-status` | `off` | Prepend a git and agent-count segment to `status-right`. |
| `@agents-command-pattern` | `^([0-9]+(\.[0-9]+)+\|claude)$` | Which panes count as agents, matched against `pane_current_command`. |
| `@agents-idle-glyph` | `✳` | Title prefix meaning "waiting on you". |
| `@agents-copy-command` | auto | Clipboard command. Falls back to `pbcopy`, `wl-copy` or `xclip`. |

With the session bar on, an agent that starts waiting while you are elsewhere
puts a yellow `●` on its session in the bar, and on its window when
`window-status-format` shows `#{@agents-unseen}`. Visiting the window clears it.

On a client under 100 columns (a phone), each status line gets a blank twin
below it with the same click ranges, so every label is two rows tall to tap.
tmux counts status lines per session, so a session follows the width of the
client that last used it. The session bar also starts with a `⌕` button that
opens the picker (needs `set -g mouse on` and the jump key on).

Parked panes show in the bar too, see [Parking agents](#in-the-status-bar).

Example:

```tmux
set -g @agents-ignore-sessions 'scratch background'
set -g @agents-notify-command 'ntfy publish mytopic'
set -g @agents-status on
set -g @plugin 'vfmatzkin/tmux-agents'
```

## How it decides a pane is an agent

Up to 2.1.355 Claude Code execs a version-named binary, so `pane_current_command`
on one of its panes is a bare version like `2.1.233`. From 2.1.356 it reports
`claude`. The default detection rule matches both. State then comes from
the terminal title, which starts with `✳` while the agent waits on you and with
an animated glyph while it works.

For a different agent CLI, point `@agents-command-pattern` at whatever its
panes report and set `@agents-idle-glyph` to whatever its title uses. Check
what yours looks like with:

```sh
tmux list-panes -a -F '#{pane_current_command}  #{pane_title}'
```

All of this lives in `scripts/agent-scan.sh`, which is the only file that
classifies panes. Everything else reads its output.

## The reaper

Deleting a git worktree does not delete the tmux session that lived in it, and
a session restorer like tmux-resurrect will faithfully bring the corpse back on
every restart. `prefix + k` lists sessions where every pane's directory is
missing, lets you pick with `tab`, and kills only what you selected. Sessions
with any surviving pane are reported but never offered, and neither is the
session you are attached to. It then runs `git worktree prune` in repos it can
still reach from a live pane.

## Requirements

- tmux with `display-popup`. Developed and tested on 3.6a.
- fzf. Tested on 0.71. On fzf older than 0.70 the picker still works, but the
  rows do not flatten while you type, because that needs `change-with-nth`.
- git, for the branch and worktree parts.

## Notes

- The picker reopens itself to move, because tmux ignores `-x`, `-y`, `-w` and
  `-h` on a popup that is already open. Your query and selection carry over.
- The move key cannot be the tmux prefix. tmux hands a popup every key it
  receives, prefix included, so it has to be a key fzf itself sees.
- Clearing a query keeps the cursor's row position rather than the row it was
  on. That is how fzf behaves, and the `●` marker is the reliable way back.
- Moving the popup reopens it, so it does not rescan panes on a move. Pressing
  shift-arrow repeatedly is safe: keys arriving during the reopen are not lost.
- Window folds reset every time you open the picker. Session folds persist
  until you unfold them (or the session dies). Both survive moving the popup.
  Unfolding a window can push the list past the popup height, which scrolls,
  because tmux cannot resize a popup that is already open.
- Switching to a tab that needs a different size, or resizing the terminal,
  reopens the popup at the new size (a `client-resized` hook pokes fzf over
  its `--listen` socket). A popup you never nudged stays centred.
- The watcher skips the pane you are currently looking at, and seeds panes that
  are already idle at startup, so launching it does not announce everything at
  once.

## License

MIT

## board: a to-do pane shared with the orchestrating agent

When one agent orchestrates several others, the things that need *you* (a key to create, a
preview to review, a yes/no) scroll away in its chat. `board` keeps them in a pane you can act on.

```
board pane --sessions myproj      # split the current window, open the board on the right
```

In the pane: `j`/`k` move, enter (or `o`) opens the link, `u` copies it, `d` done, `s` skip, `y` yes, `n` no, `c` comment,
`f`/`F` (or tab) cycle the filter: all, then each tmux window named in item tags (`-w`) or in the session.
Each action is appended to an event log. The agent streams it and acts without being told:

```
board add -s decide -w web -l https://... "Ship the preview? y/n"   # agent: new item, prints its id
board wait                                                   # agent: blocks until the human finished a batch, prints it
board reply 3 "DMARC added, novedades resumed"               # agent: answer, reopens the item
board rm 3                                                   # agent: resolved, gone from the pane
```

Sections: `do`, `review`, `decide`, `wait`. Storage lives outside the repo, in
`~/.local/state/board/<project>/` (override with `BOARD_DIR`), keyed by the git toplevel, so every
project has its own board and nothing needs ignoring. `watch` keeps a cursor, so actions taken
while no agent was listening arrive on the next `watch`. In Claude Code, run `board wait` as a
background command: it returns only when the human is not typing and nothing new arrived for 8 s,
so the agent never acts on half a batch. Pasting into the pane opens a comment with the pasted
text, `e` writes a long note in $EDITOR, and an action prompt left empty sends itself after 45 s.
