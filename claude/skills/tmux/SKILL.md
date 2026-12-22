---
name: tmux
description: >
  Read, steer and wait on tmux sessions, windows and panes (other Claude/codex agents, shells)
  through the `tm` CLI instead of raw tmux. Use whenever the task mentions a tmux session, window
  or pane, another agent's window, "what is the agent doing", "check the pane", "send this to the
  agent", "wait until it finishes", "run this in that window", or when you would otherwise type
  `tmux capture-pane`, `tmux send-keys`, `tmux list-*` or `tmux display-message`.
allowed-tools: Bash, Read, Write
---

# tmux via `tm`

`tm` is on PATH (`~/Code/tmux-agents/scripts/tm`). It resolves targets, reads agent state from
the screen, and verifies that what you sent was actually submitted. Raw `tmux` calls are blocked
by a hook and would make you guess line counts and key names; use the verbs below.

## Verbs

| verb | use it for |
| --- | --- |
| `tm ls [session ...] [--json]` | every pane: STATE, AGE (since the state last changed), CMD, BRANCH, CWD, TITLE. Start here. |
| `tm state <target>` | one line; exit 0 idle, 1 busy, 2 shell, 3 other process, 4 dead, 5 gone. `(composer has text)` means a prompt sits unsent. |
| `tm peek <target> [-n 30] [--new] [--all]` | screen tail, blank lines dropped. `--new` prints only what appeared since your last peek of that pane. |
| `tm wait <target> [--timeout 600] [--settle 3]` | block until the agent is idle, then print what is new. Exit 124 on timeout. Use this instead of sleep/poll loops. |
| `tm send <target> "text"` / `tm send <target> -f FILE [--wait]` | type and submit to an agent (or a shell). Confirms the agent went busy; re-sends Enter when a paste swallowed it. `--wait` then waits and prints the reply. |
| `tm run <target> -- CMD` | run CMD in a shell pane and get only its output and exit code back. Refuses agent panes. |
| `tm spawn <session> <window> <cwd> [--prompt-file F] -- CMD` | new window (session created if missing), waits for a shell, launches CMD, confirms it took over the pane. |
| `tm new <session> [-c DIR] [-n WINDOW]` | detached session with one shell. |
| `tm resolve <query>` | canonical `session:window.pane` for a name or substring. |

There is no kill verb. Tearing down a session, window, pane, stack or worktree is Fran's call.
Ask, do not kill.

## Targets

`session`, `session:window` (index or name), `session:window.pane`, `%pane-id`, or a unique
substring of `session:window`. A miss or an ambiguity prints the candidate list on stderr and
exits 5. Never assume the active window: tmux falls back to it silently, `tm` does not.

## States

- `idle`: agent drawn at its prompt, nothing running. `idle+text` in `tm ls`: text sits in the
  composer unsent. Send Enter with `tm send <target> ""` is NOT supported; re-send the prompt.
- `busy`: a spinner line (`Verb… (12s · ...)` or `esc to interrupt`) sits above the composer.
- `shell`: a bare shell (zsh/bash). Use `tm run` here, unless the pane is parked.
  A parked pane is a shell with a `... --resume <id>` command typed and not submitted (`tm peek`
  shows it). `tm send` and `tm run` would type after it and press Enter. Leave it alone.
- `proc`: some other foreground process (vite, pytest, ssh).
- `dead` / `gone`: pane exited / target does not exist.

The pane title and `pane_current_command` are not state signals: Claude Code keeps the idle glyph
in the title through a whole turn, and the command reads as a shell while a tool runs.

## Patterns

```bash
tm ls                                   # orient
tm peek feature-x -n 40         # what is on screen
tm send feature-x -f "$SP/steer.txt" --wait --timeout 900   # steer and read the reply
tm wait long-task --timeout 1800     # long task; prints the new output when it ends
tm run tm-test:shell -- git -C ~/Code/x status --short             # shell pane as a remote
tm spawn review worker ~/Code/x --prompt-file "$SP/kickoff.txt" -- claude --dangerously-skip-permissions
```

Write multi-line prompts to a file in the scratchpad and use `-f`; do not inline them. A `send`
to a busy agent queues behind the current turn (tm says so); pass `--force` to silence the note.
`--wait` defaults to a 600s timeout; raise it for real work.

Escape hatch: a command containing `TM_RAW=1` passes the guard when `tm` genuinely lacks a verb.
Say why in the reply.

## board (human to-do pane)

When you orchestrate and something needs the human (do, review, decide), put it on the board
instead of only saying it in chat: `board add -s do|review|decide|wait [-w WINDOW] [-l URL] "text"`
(`-w` = the tmux window the item concerns; the pane filters by it). Keep a
watcher armed: Bash run_in_background `board wait` returns only when the human is not typing a
note and nothing new arrived for 8 s (`--quiet`), prints the batch, exits; relaunch it after
acting. Never act on a half-written batch. Each line is a human action (`board #3 done note="..."`). Act on it, then `board rm 3`, or `board reply 3
"..."` when it needs another round. Open the pane once per orchestrator window with
`board pane --sessions <tmux session>`. Full usage: `board -h`, README of tmux-agents.
