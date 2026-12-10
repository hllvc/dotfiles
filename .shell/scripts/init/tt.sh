#!/usr/bin/env bash

export TMUX_TMPDIR="${HOME}/.tmux/sockets"

socket="$1"

if [[ -z "$socket" ]]; then
  sleep 0.15
  if (( $(tput lines) < 35 )); then
    cd ~ && exec "${SHELL:-/bin/zsh}" -l
  fi
fi

# No socket given: the shared picker (live servers most recently used first,
# restorable backups, new name, or no tmux). It re-runs this script for a socket
# that has to be started.
if [[ -z "$socket" ]]; then
  # Inside tmux, move this client (same as prefix G) instead of nesting tmux.
  if [[ -n "$TMUX" ]]; then
    exec "$HOME/.shell/scripts/tmux/switch-socket.sh" "$(tmux display-message -p '#{client_name}')"
  fi
  exec "$HOME/.shell/scripts/tmux/switch-socket.sh" --tt
fi
readonly socket

if [[ -z "$socket" ]]; then
  exit 0
elif [[ "$socket" == "no_tmux" ]]; then
  "$HOME/.shell/scripts/gt.sh" "no_tmux"
  exit 0
fi

# Put this socket first in the picker's history, so prefix C-g knows where you were.
"$HOME/.shell/scripts/tmux/switch-socket.sh" --record "$TMUX_TMPDIR/tmux-$(id -u)/$socket"

if [[ -n "$TMUX" ]]; then
  tmux detach
fi

if tmux -L "$socket" has-session &>/dev/null; then
  if (( $# > 1 )); then
    shift
    # We use $* explicity like this to expand other parameters to command
    # shellcheck disable=SC2048,SC2086
    tmux -L "$socket" $*
  else
    tmux -L "$socket" at
  fi
else
  tmux -L "$socket" start-server
  if tmux -L "$socket" has-session &>/dev/null; then
    tmux -L "$socket" at
  else
    tmux -L "$socket"
  fi
fi
