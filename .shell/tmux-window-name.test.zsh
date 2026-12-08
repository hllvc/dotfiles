#!/usr/bin/env zsh
#
# Checks .shell/tmux-window-name against a real bare+worktree repo (git init
# + clone --bare + worktree add in a temp dir; commits use a temp
# GIT_CONFIG_GLOBAL, your git config is never read) and a throwaway tmux server
# (-L sw-wname-<pid>, -f /dev/null), killed and its socket removed on exit. The
# tmux server you run it from is never addressed. tmux is wrapped to count
# calls. Prints the chpwd cost at the end. Needs tmux and git.
#
#   tmux-window-name.test.zsh

emulate -R zsh
setopt extended_glob
here=${0:A:h}
tmp=$(mktemp -d)
tmp=${tmp:A}
srv=sw-wname-$$
cleanup() {
  local p
  p=$(command tmux -L $srv display -p '#{socket_path}' 2>/dev/null)
  command tmux -L $srv kill-server 2>/dev/null
  [[ -n $p ]] && rm -f $p
  rm -f $HOME/.tmux/pane-env/$srv-*(N)
  rm -rf $tmp
}
trap cleanup EXIT
integer pass=0 fail=0 calls=0
is() { [[ $2 == "$3" ]] && (( ++pass )) || { (( ++fail )); print -r "FAIL  $1: want '$3', got '$2'"; } }

export GIT_CONFIG_GLOBAL=$tmp/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --global user.name test; git config --global user.email test@example.invalid
git config --global commit.gpgsign false; git config --global init.defaultBranch main
mkrepo() { # $1 = repo dir name
  git init -q $tmp/seed-$1 && git -C $tmp/seed-$1 commit -q --allow-empty -m init
  git clone -q --bare $tmp/seed-$1 "$tmp/$1/.bare"
  git -C "$tmp/$1/.bare" worktree add -q ../main main
  git -C "$tmp/$1/.bare" worktree add -q -b feat/x ../feat-x
  mkdir -p "$tmp/$1/main/sub/deep"
}
mkrepo myrepo
mkrepo "we#ird,re'po}"
git init -q $tmp/plain && mkdir $tmp/plain/sub

command tmux -L $srv -f /dev/null new -d -s s -n myrepo -x 80 -y 10 "zsh -f"
command tmux -L $srv neww -d -t s:1 -n claude "zsh -f" \; neww -d -t s:2 -n myrepo:old "zsh -f" \
  \; neww -d -t s:3 -n myrepo2 "zsh -f" \; neww -d -t s:4 -n "we#ird,re'po}" "zsh -f"
sock=$(command tmux -L $srv display -p '#{socket_path}')
pane() { command tmux -L $srv display -p -t s:$1 '#{pane_id}'; }
wname() { command tmux -L $srv display -p -t s:$1 '#{window_name}'; }
tmux() { (( calls++ )); command tmux -S $sock "$@"; }

export TMUX=$sock,1,0 TMUX_PANE=$(pane 0)
cd $tmp/myrepo/main
source $here/tmux-window-name
is "start in worktree renames repo-named window" "$(wname 0)" myrepo:main
is "one tmux call at start" $calls 1
cd sub/deep; cd ..; cd $tmp/myrepo/main
is "cd within the same worktree: no tmux call" $calls 1
cd $tmp/myrepo/feat-x
is "branch with a slash" "$(wname 0)" myrepo:feat/x
is "one call per worktree change" $calls 2
calls=0
cd $tmp; cd /; cd $tmp/plain/sub; cd $tmp/myrepo; cd $tmp/myrepo/.bare
is "outside worktrees (plain repo, bare root, /): no tmux call" $calls 0

for w exp in 1 claude 2 myrepo:main 3 myrepo2; do
  TMUX_PANE=$(pane $w) _TMUX_WNAME_LAST=; cd $tmp
  cd $tmp/myrepo/main
  is "window '$exp' after cd" "$(wname $w)" $exp
done

TMUX_PANE=$(pane 0) _TMUX_WNAME_LAST=
git -C $tmp/myrepo/feat-x checkout -q --detach
sha=$(git -C $tmp/myrepo/feat-x rev-parse --short=7 HEAD)
cd $tmp/myrepo/feat-x
is "detached HEAD: short sha" "$(wname 0)" myrepo:$sha

TMUX_PANE=$(pane 4) _TMUX_WNAME_LAST=
cd "$tmp/we#ird,re'po}/feat-x"
is "repo name with # , ' } is escaped" "$(wname 4)" "we#ird,re'po}:feat/x"

# Cost of the hook itself, as chpwd runs it (cd inside zsh, hooks included).
TMUX_PANE=$(pane 1)  # 'claude': the call is made but the server declines
a=$tmp/myrepo/main b=$tmp/myrepo/feat-x
typeset -F SECONDS
t0=$SECONDS; for i in {1..50}; do cd $a; cd $b; done; t1=$SECONDS
for i in {1..50}; do cd $a; cd $a/sub; done; t2=$SECONDS
for i in {1..50}; do cd $tmp; cd $tmp/plain/sub; done; t3=$SECONDS
chpwd_functions=(); for i in {1..50}; do cd $tmp; cd $tmp/plain/sub; done; t4=$SECONDS
printf 'cost per cd (100 cds each): worktree switch %.2f ms, same worktree %.3f ms, outside repos %.3f ms, bare cd %.3f ms\n' \
  $(( (t1-t0)*10 )) $(( (t2-t1)*10 )) $(( (t3-t2)*10 )) $(( (t4-t3)*10 ))

print "$pass passed, $fail failed"
(( fail == 0 ))
