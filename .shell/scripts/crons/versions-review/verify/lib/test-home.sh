# shellcheck shell=bash
# Shared by the tmux plugin verify suites (<tool>.test.sh); sourced, never run.
#
# Each case runs the verify script from the repo root with HOME set to a temp
# dir holding a copy of ~/.tmux/plugins (no .git), a link to ~/.shell and
# ~/.tmux.conf linked to the repo copy (tpm reads its @plugin list from there,
# not from -f), so a case can break a plugin without touching the installed
# ones. The script starts and cleans up its own verify-<tool> server.
#
#   fresh                     new temp HOME with pristine plugins
#   run <script> [version]    run it; sets out, rc
#   check <ok?> <description>

set -u

here="$(cd "$(dirname "${BASH_SOURCE[1]}")" && pwd -P)"
repo="$(cd "$here/../../../../.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
declare -i pass=0 failn=0 n=0
home="" out="" rc=0
V=abcdef1

check() {
  if [[ "$1" == 1 ]]; then pass+=1; else failn+=1; printf 'FAIL  %s\n' "$2"; [[ -n "$out" ]] && printf '      %s\n' "$out"; fi
}

fresh() {
  n+=1
  home="$tmp/h$n"
  mkdir -p "$home/.tmux/plugins"
  rsync -a --exclude .git "$HOME/.tmux/plugins/" "$home/.tmux/plugins/"
  ln -s "$HOME/.shell" "$home/.shell"
  ln -s "$repo/.tmux.conf" "$home/.tmux.conf" # tpm reads @plugin lines here, not from -f
}

# shellcheck disable=SC2034 # out and rc are read by the suites
run() {
  rc=0
  out="$(cd "$repo" && HOME="$home" bash "$here/$1" "${2:-$V}" 2>&1)" || rc=$?
}

done_tests() {
  printf '%d passed, %d failed\n' "$pass" "$failn"
  ((failn == 0))
}
