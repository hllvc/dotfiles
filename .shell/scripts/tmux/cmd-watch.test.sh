#!/usr/bin/env bash
#
# Checks the running/finished command markers: @cmd_state and the [11] hooks
# from .tmux.conf with real processes in panes (OSC 133 typed around them),
# cmd-watch.sh (result + bell only for a long job or a dead server in a window
# nobody looks at), the shared status-interval recount, and the drawn window
# list. Runs a throwaway inner server (-L jobs-test-<pid>) and an outer one (-L
# jobs-outer-<pid>) whose pane is the client attached to it; both are killed
# and their sockets removed on exit. The bell is stubbed (CMD_WATCH_BELL_LOG).
# The tmux server you run it from is never addressed. Needs tmux and zsh.
# Takes about 30 s.
#
#   cmd-watch.test.sh

set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
script="$here/cmd-watch.sh"
waiting="$here/../claude-hooks/tmux-waiting.sh"
conf="$here/../../../.tmux.conf"
tmp="$(mktemp -d)"
in="jobs-test-$$" out="jobs-outer-$$"
bells="$tmp/bells"
cleanup() {
  local s p
  pkill -f "tail -f $tmp/" 2>/dev/null
  for s in "$out" "$in"; do
    p="$(tmux -L "$s" display -p '#{socket_path}' 2>/dev/null)"
    tmux -L "$s" kill-server 2>/dev/null
    [[ -n "$p" ]] && rm -f "$p"
    rm -f "$HOME/.tmux/pane-env/$s-"*
  done
  rm -rf "$tmp"
}
trap cleanup EXIT
command -v tmux >/dev/null || { echo "tmux not found in PATH"; exit 1; }
unset TMUX TMUX_PANE
declare -i pass=0 fail=0

check() { # <ok?> <description>
  if [[ "$1" == 1 ]]; then pass+=1; else fail+=1; printf 'FAIL  %s\n' "$2"; fi
}
is() { [[ "$2" == "$3" ]] && check 1 || check 0 "$1: want '$3', got '$2'"; }

t() { tmux -L "$in" "$@"; }
o() { tmux -L "$out" "$@"; }

# Inner server: window 0 (visible) and 1-3 (hidden), each a plain zsh.
# Options, formats and the [11] hooks come from .tmux.conf, with the script
# paths pointed at this repo.
t -f /dev/null new -d -s s -x 100 -y 10 "zsh -f"
sock="$(t display -p '#{socket_path}')"
t neww -d -t s:1 "zsh -f" \; neww -d -t s:2 "zsh -f" \; neww -d -t s:3 "zsh -f"
t set -g status on \; set-environment -g CMD_WATCH_BELL_LOG "$bells"
{
  grep -E '^set -g (@cmd_|window-status-(current-)?format )' "$conf"
  grep -E '^set-hook -g [a-z-]+\[11\] ' "$conf" |
    sed -e "s#~/.shell/scripts/tmux/cmd-watch.sh#$script#" -e "s#~/.shell/scripts/claude-hooks/tmux-waiting.sh#$waiting#"
} >"$tmp/conf"
t source-file "$tmp/conf" || check 0 "options/formats/hooks from .tmux.conf do not load"
is "hooks loaded" "$({ t show-hooks -g; t show-hooks -gw; } | grep -c '\[11\] ')" 5
for i in 0 1 2 3; do
  eval "p$i=\$(t display -p -t s:$i '#{pane_id}') w$i=\$(t display -p -t s:$i '#{window_id}')"
done
ival() { t display -p '#{status-interval}'; }
opt() { t display -p -t "$1" "#{$2}"; }
state() { t display -p -t "$1" '#{E:@cmd_state}'; }
finish() { env TMUX="$sock,1,0" CMD_WATCH_BELL_LOG="$bells" "$BASH" "$script" finish "$@"; }
sweep() { env TMUX="$sock,1,0" "$BASH" "$waiting" sweep </dev/null; }
nbells() { sleep "${1:-2.2}"; [[ -f "$bells" ]] && wc -l <"$bells" | tr -d ' ' || echo 0; rm -f "$bells"; }
osc() { t send -t "$1" "printf '\\e]133;C;\\a'; $2; printf '\\e]133;D;%s\\a' \$?" Enter; }
frame() { sleep "${1:-0}"; o capture-pane -p -e -t o | tail -n 1; }
wait_for() { # <want> <command...>: poll ~3 s
  local i
  for i in $(seq 60); do [[ "$("${@:2}")" == "$1" ]] && return; sleep 0.05; done
}

# Outer server, whose pane attaches to the inner one: s:0 is visible.
o -f /dev/null new -d -s o -x 100 -y 12 "env -u TMUX tmux -L $in attach -t s"
wait_for "$w0" t list-clients -F '#{window_id}'
is "client attached" "$(t list-clients -F '#{window_id}')" "$w0"

# Real commands: a job, a server and a session in hidden windows.
osc "$p1" "sleep 9"
: >"$tmp/srv.log"
osc "$p2" "tail -f $tmp/srv.log"
osc "$p3" "less $conf"
sleep 1
is "first 5 s: no marker, interval untouched" "$(state "$p1")$(state "$p2")$(state "$p3") $(ival)" " 15"
sleep 4.6
is "after 5 s: states" "$(state "$p1"),$(state "$p2"),$(state "$p3")" "job,server,"
is "after 5 s: @cmd_ran" "$(opt "$p1" @cmd_ran),$(opt "$p2" @cmd_ran),$(opt "$p3" @cmd_ran)" "sleep,tail,less"
is "running job: interval 1" "$(ival)" 1
seen=""
for i in 1 2 3; do seen+="$(frame 0.9)"; done
[[ "$seen" == *$'1\e[37m:'* && "$seen" == *$'1\e[90m:'* ]] && check 1 ||
  check 0 "running job: ':' does not blink white/gray: $(printf '%q' "$seen")"
[[ "$seen" == *$'2\e[37m:'* && "$seen" != *$'2\e[90m:'* ]] && check 1 ||
  check 0 "running server: ':' not steady white: $(printf '%q' "$seen")"
[[ "$seen" == *' 3:zsh'* || "$seen" == *' 3:less'* ]] && check 1 ||
  check 0 "session: not plain: $(printf '%q' "$seen")"
wait_for "" opt "$p1" @cmd_ran
sleep 0.5
is "short job finished: nothing left" "$(opt "$p1" @cmd_ran)|$(opt "$w1" @cmd_result)|$(state "$p1") $(ival)" "|| 15"
is "short job: bells" "$(nbells 0.1)" 0
pkill -f "tail -f $tmp/srv.log"
wait_for fail opt "$w2" @cmd_result
is "server killed: fail" "$(opt "$w2" @cmd_result)|$(opt "$p2" @cmd_ran)" "fail|"
is "server killed: bells" "$(nbells)" 3
f="$(frame 1.2)"
[[ "$f" == *$'\e[31m2\e[1m:'* ]] && check 1 || check 0 "result fail drawn: $(printf '%q' "$f")"
t send -t "$p3" q
wait_for "" opt "$p3" @cmd_ran
is "session quit: nothing" "$(opt "$w3" @cmd_result)" ""
t select-window -t s:2
wait_for "" opt "$w2" @cmd_result
is "visit clears result" "$(opt "$w2" @cmd_result)" ""
t select-window -t s:0

# cmd-watch.sh finish on its own: the 30 s threshold, visibility, kinds.
finish "$p1" "$w1" 0 31 make
is "long job, hidden window" "$(opt "$w1" @cmd_result)" ok
is "long job: bells" "$(nbells)" 3
f="$(frame 1.2)"
[[ "$f" == *$'\e[32m1\e[1m:'* ]] && check 1 || check 0 "result ok drawn: $(printf '%q' "$f")"
finish "$p1" "$w1" 2 45 make
is "long job failed" "$(opt "$w1" @cmd_result)" fail
is "long failed job: bells" "$(nbells)" 3
t set -wu -t "$w1" @cmd_result
finish "$p0" "$w0" 0 99 make
is "long job, visible window" "$(opt "$w0" @cmd_result)" ""
finish "$p1" "$w1" 0 29 make
is "job under 30 s" "$(opt "$w1" @cmd_result)" ""
finish "$p1" "$w1" 0 600 nvim
is "long session" "$(opt "$w1" @cmd_result)" ""
finish "$p1" "$w1" 0 600 2.1.337
is "long claude (version name)" "$(opt "$w1" @cmd_result)" ""
finish "$p1" "$w1" 0 600 watch
is "server, exit 0" "$(opt "$w1" @cmd_result)" ""
is "no bells so far" "$(nbells 1)" 0
t set -p -t "$p1" @cmd_ran x
finish "$p1" "$w1" 0 1 x
is "finish drops @cmd_ran" "$(opt "$p1" @cmd_ran)" ""

# Interval: Claude state and a running job share one recount.
osc "$p1" "sleep 8"
sleep 5.5
t set -p -t "$p0" @cc_state_pane busy
sweep; is "claude busy + job" "$(opt "$p0" @cc_state) $(ival)" "busy 1"
t set -pu -t "$p0" @cc_state_pane
sweep; is "job only" "$(opt "$p0" @cc_state) $(ival)" " 1"
t set -p -t "$p1" @cc_state_pane wait
sweep
f="$(frame 1.2)"
[[ "$f" == *$'\e[1m\e[33m1'* || "$f" == *$'\e[33m\e[1m1'* ]] && check 1 || check 0 "claude wins over job: $(printf '%q' "$f")"
t set -pu -t "$p1" @cc_state_pane
wait_for "" opt "$p1" @cmd_ran
sleep 0.5
is "all done" "$(opt "$p1" @cc_state)$(state "$p1") $(ival)" " 15"

# Failure modes: quiet, exit 0.
for args in "" "finish" "finish x y 0 40 make" "finish $p1 $w1 0 40"; do
  # shellcheck disable=SC2086
  o2="$(env TMUX="$sock,1,0" "$BASH" "$script" $args)"; rc=$?
  [[ -z "$o2" && $rc == 0 ]] && check 1 || check 0 "bad args '$args': exit $rc, output $o2"
done
o2="$(env TMUX="$tmp/nosock,1,0" "$BASH" "$script" finish "$p1" "$w1" 0 40 make)"; rc=$?
[[ -z "$o2" && $rc == 0 ]] && check 1 || check 0 "dead server: exit $rc, output $o2"

printf '%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
