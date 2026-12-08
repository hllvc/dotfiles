#!/usr/bin/env bash
#
# Give plugin keys a note, so prefix+? (keys-help.sh) lists them. tpm plugins bind
# their keys without one. Each key is re-bound with the command the plugin itself
# just set (read back from list-keys), never a copy kept here, so a plugin update
# that changes its command is picked up as is. Run from .tmux.conf after tpm.
#
# A key in the table below that no plugin bound is reported in the status line:
# a plugin option or default key changed, and the table needs updating.

set -u

# key<TAB>note; keys must match the plugin options in .tmux.conf
# (@extrakto_key, @fzf-url-bind, @resurrect-save) or the plugins' defaults.
notes='a	★ pick text from the pane (extrakto)
u	★ open urls from the pane (fzf-url)
S	★ save environment (resurrect)
I	★ install plugins (tpm)
U	★ update plugins (tpm)
M-u	★ remove uninstalled plugins (tpm)'

missing=()
while IFS=$'\t' read -r key note; do
  line=$(tmux list-keys -T prefix -- "$key" 2>/dev/null | head -1)
  if [[ -z "$line" ]]; then
    missing+=("$key")
    continue
  fi
  # list-keys prints a ready-to-source command: bind-key [-r] -T prefix <key> <cmd>.
  # Insert the note right after "bind-key" and source it back.
  # (notes hold no " or $, so plain double quotes are safe for tmux's parser)
  printf '%s\n' "bind-key -N \"$note\" ${line#bind-key }" | tmux source-file -
done <<< "$notes"

if (( ${#missing[@]} )); then
  tmux display-message "plugin-key-notes: no binding for ${missing[*]} (plugin key changed?)"
fi
