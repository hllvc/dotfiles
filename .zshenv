# Read by every zsh, including non-interactive SSH commands (`ssh host tmux ...`)
# that skip .zprofile/.zshrc. Keep it to environment that has to be everywhere.

# tmux sockets in one place, so every launcher (tt, a phone SSH login, scripts)
# reaches the same servers; tmux otherwise falls back to /tmp/tmux-$UID.
export TMUX_TMPDIR="$HOME/.tmux/sockets"
