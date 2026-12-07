# tmux

Tmux helper scripts.

[Back to scripts](../)

## Scripts

| Script | Description |
|--------|-------------|
| `new-session.sh` | Creates a new tmux session with optional gbare repo setup and automatic window creation |
| `move-window.sh` | Moves the current tmux window to another session selected via fzf |
| `clean-sockets.sh` | Removes sockets picked in an fzf multi-select together with their tmux-resurrect backups; live servers are killed without saving and the current server is never listed. `prefix X` in tmux. Alias: `tclean` |
| `switch-socket.sh` | Moves this client to another live tmux server (socket), in the same window (`detach-client -E`). `prefix G`: fzf picker, most recently used first, with a window preview; also lists `/tmp` sockets (servers started without `TMUX_TMPDIR`). `prefix C-g`: straight back to the previous socket. History in `$XDG_STATE_HOME/tmux/socket-mru` |
| `prune-review.sh` | Reviews stale sessions in an fzf multi-select and kills the ones you mark. `--has-stale` only reports whether any exist (the `prefix K` popup uses it). Alias: `tprune` |
| `todo-popup.sh` | Opens the todo file of the pane's repo (nvim, lua/todo) in a popup; `q` or `M-t` closes it |
| `replace-pane.sh` | Replaces the current pane with a fresh login shell in place, keeping cwd, title and exported env, and relaunching editors/claude. Alias: `treplace`; `prefix C-r` in tmux |
| `resurrect-claude.sh` | tmux-resurrect post-save hook: rewrites saved `claude ...` pane commands (ps loses the quoting around `--settings` JSON) to the `claude --resume <id>` / `cmcp ... -- --resume <id>` relaunch from `claude-pane.sh` |
