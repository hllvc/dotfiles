#!/usr/bin/env bash
#
# Move tmux-suspend from its root key (@suspend_key, F2) to prefix+C-b, using the
# commands the plugin itself just bound (read back from list-keys, never copied
# here, so plugin updates carry over). Run from .tmux.conf after tpm.
#
#   not suspended:  prefix C-b       suspend (keys go to the nested tmux)
#   suspended:      C-f C-b          resume
#                   C-f C-f          send a literal C-f to the nested tmux
#
# While suspended the plugin sets prefix to none and key-table to "suspended";
# keys unbound there pass through to the pane, so C-f is the only one taken.

set -u

src=$(tmux show-option -gqv @suspend_key)
src=${src:-F12}
suspend_line=$(tmux list-keys -T root -- "$src" 2>/dev/null | head -1)
resume_line=$(tmux list-keys -T suspended -- "$src" 2>/dev/null | head -1)

if [[ -z "$suspend_line" || -z "$resume_line" ]]; then
  tmux display-message "suspend-keys: tmux-suspend has no $src binding (plugin changed?)"
  exit 0
fi

# "bind-key [flags] -T <table> <key> <command...>" -> "<command...>"
_cmd() { sed -E 's/^bind-key( +-[a-zA-Z]+)* +-T +[^ ]+ +[^ ]+ +//' <<< "$1"; }

tmux source-file - <<EOF
unbind-key -T root -- $src
unbind-key -T suspended -- $src
bind-key -N "★ suspend: keys go to the nested tmux" -T prefix C-b $(_cmd "$suspend_line")
bind-key -T suspended C-f switch-client -T suspended-prefix
bind-key -T suspended-prefix C-b $(_cmd "$resume_line")
bind-key -T suspended-prefix C-f send-keys C-f
EOF
