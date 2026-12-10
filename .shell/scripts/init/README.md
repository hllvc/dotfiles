# init

Startup and initialization scripts.

[Back to scripts](../)

## Scripts

| Script | Description |
|--------|-------------|
| `tt.sh` | Ghostty's startup command. `tt <socket>` attaches to that tmux server, starting it (continuum restores its backup) if needed, and records it in the picker's history; plain `tt` opens the socket picker (`tmux/switch-socket.sh`), or, inside tmux, moves the current client like `prefix G` |
