# tmux

Tmux helper scripts.

[Back to scripts](../)

## Scripts

| Script | Description |
|--------|-------------|
| `new-session.sh` | Creates a new tmux session with optional gbare repo setup and automatic window creation |
| `move-window.sh` | Moves the current tmux window to another session selected via fzf |
| `clean-sockets.sh` | Removes sockets picked in an fzf multi-select together with their tmux-resurrect backups and pane env snapshots; live servers are killed without saving and the current server is never listed. `prefix X` in tmux. Alias: `tclean`; `tclean --dead` removes dead sockets without a backup, no prompt |
| `switch-socket.sh` | Socket (server) picker shared by tmux and `tt`: live servers most recently used first, then restorable backups (↻), with a window preview. Enter attaches, `ctrl-s` picks a session, `ctrl-x` kills a server, a new name starts one; `ctrl-a` switches to every session on every server (`server: session`, this one included), where `ctrl-x` kills a session. `prefix G` opens it (moves this client in place via `detach-client -E`); `prefix C-g` goes straight back to the previous socket. History in `$XDG_STATE_HOME/tmux/socket-mru` |
| `prune-review.sh` | Reviews stale sessions in an fzf multi-select and kills the ones you mark. `--has-stale` only reports whether any exist (the `prefix K` popup uses it). Alias: `tprune` |
| `todo-popup.sh` | Opens the todo file of the pane's repo (nvim, lua/todo) in a popup; `q` or `M-t` closes it |
| `replace-pane.sh` | Replaces the current pane with a fresh login shell in place, keeping cwd, title and exported env, and relaunching editors/claude. Alias: `treplace`; `prefix C-r` in tmux (asks first unless the pane runs zsh, nvim or claude) |
| `claude-pane.sh` | Prints the relaunch command (`claude --resume <id>` / `cmcp ... -- --resume <id>`) for the live Claude session in a pane; exits 1 with no output when there is none. Used by `replace-pane.sh`, `mcp-resume.sh`, `resurrect-claude.sh` and the `prefix C-p` guard |
| `mcp-resume.sh` | Restarts a pane's Claude session with MCP servers picked in fzf (`cmcp <picks> -- --resume <id>` via `replace-pane.sh`). `prefix C-p` in tmux, only in a Claude pane |
| `resurrect-claude.sh` | tmux-resurrect post-save hook: rewrites saved `claude ...` pane commands (ps loses the quoting around `--settings` JSON) to the `claude --resume <id>` / `cmcp ... -- --resume <id>` relaunch from `claude-pane.sh` |
| `keys-help.sh` | Searchable list of prefix keys that have a note (`bind -N`), ours (notes starting with ★) first, then tmux's defaults; Enter closes the popup and presses that key on the client. `--list` prints the list. `prefix ?` in tmux (replaces the default `list-keys`) |
| `plugin-key-notes.sh` | Run by `.tmux.conf` after tpm: re-binds each plugin key (extrakto `a`, fzf-url `u`, resurrect `S`, tpm `I`/`U`/`M-u`) with the command the plugin itself just bound plus a ★ note, so `prefix ?` lists them. A key no plugin bound shows a status-line warning |
| `suspend-keys.sh` | Run by `.tmux.conf` after tpm: moves tmux-suspend from F2 to `prefix C-b`, reusing the plugin's own commands. While suspended, `C-f C-b` resumes and `C-f C-f` sends `C-f` to the nested tmux |
| `cmd-watch.sh` | `pane-command-finished` hook (OSC 133, no shell hook): a command still running 5 s in is classified by process name (`@cmd_session_re` / `@cmd_server_re` in `.tmux.conf`); a job that ran ≥ 30 s or a server that exited non-zero, in a window no attached client shows, leaves `@cmd_result` ok/fail (green/red number until visited) and rings the bell 3× on every client; then recounts status-interval through `tmux-waiting.sh`. Tests: `cmd-watch.test.sh` |

## Other binds

| Bind | Action |
|------|--------|
| `prefix ?` | Key help popup (`keys-help.sh`): fzf over prefix keys with notes, Enter runs the key |
| `prefix e` | Menu of config files to edit in a popup nvim: `t` tmux.conf, `z` zshrc, `s` ssh config |
