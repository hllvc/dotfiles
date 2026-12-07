#!/usr/bin/env bash

MASON_BIN="$HOME/.local/share/nvim/mason/bin"
LOCAL_BIN="$HOME/.local/bin"

if [[ ! -d "$MASON_BIN" ]]; then
  echo "Mason bin not found: $MASON_BIN"
  exit 1
fi

mkdir -p "$LOCAL_BIN"

BREW_BIN="/opt/homebrew/bin"

created=0
updated=0
skipped=0
removed=0

for bin in "$MASON_BIN"/*; do
  name="$(basename "$bin")"
  target="$LOCAL_BIN/$name"

  # Homebrew is the single source for tools it ships (jq, shellcheck, ...):
  # don't shadow them, and drop an older Mason link that already does.
  if [[ -e "$BREW_BIN/$name" ]]; then
    if [[ -L "$target" && "$(readlink "$target")" == "$MASON_BIN"/* ]]; then
      rm "$target"
      echo "removed: $name (Mason link shadowed brew)"
      ((removed++))
    fi
    echo "skipped: $name (brew provides)"
    ((skipped++))
    continue
  fi

  if [[ -L "$target" ]]; then
    existing="$(readlink "$target")"
    if [[ "$existing" == "$bin" ]]; then
      ((skipped++))
      continue
    fi
    ln -sf "$bin" "$target"
    echo "updated: $name ($existing -> $bin)"
    ((updated++))
  elif [[ -e "$target" ]]; then
    echo "skipped: $name (non-symlink file exists)"
    ((skipped++))
  else
    ln -s "$bin" "$target"
    echo "created: $name"
    ((created++))
  fi
done

echo "done: $created created, $updated updated, $removed removed, $skipped skipped"
