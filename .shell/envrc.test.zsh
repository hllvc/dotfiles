#!/usr/bin/env zsh
#
# Checks .shell/envrc (allow list, load, restore on leave, re-allow after an
# edit, nested .envrc switching, the tmux-pane-env hand-off) in temp dirs with
# a temp ENVRC_ALLOW_FILE, and that `sw -c` copies the main worktree's .envrc
# into a new worktree (sw.carryDefault) in a real bare+worktree repo built with
# a temp GIT_CONFIG_GLOBAL; your git config and allow list are never read.
# Prints the chpwd cost at the end. Needs git; the sw part also fzf and bash 4.4+.
#
#   envrc.test.zsh

emulate -R zsh
here=${0:A:h}
tmp=$(mktemp -d)
tmp=${tmp:A}
trap 'rm -rf $tmp' EXIT
integer pass=0 fail=0
is() { [[ $2 == "$3" ]] && (( ++pass )) || { (( ++fail )); print -r "FAIL  $1: want '$3', got '$2'"; } }

export ENVRC_ALLOW_FILE=$tmp/state/allow
mkdir -p $tmp/a/b/c $tmp/out
print 'export EA=a; export KEEP=changed; unset GONE; export DIR=$PWD; PATH_add bin' > $tmp/a/.envrc
print 'export EB=b' > $tmp/a/b/.envrc
export KEEP=orig GONE=here
unset EA EB DIR
p0=$PATH

cd $tmp/out
source $here/envrc 2>/dev/null
out=$(cd $tmp/a 2>&1)
is "not allowed: one line" "$out" "envrc: ${tmp/#$HOME/~}/a/.envrc is not allowed (envrc allow)"
cd $tmp/a 2>/dev/null
is "not allowed: not loaded" "${EA-unset}" unset
is "warned once per file+hash" "$(cd $tmp/out; cd $tmp/a 2>&1; _ENVRC_CUR=; cd . 2>&1)" ""

envrc allow
is "allowed: loads" "$EA" a
is "allowed: changes an existing var" "$KEEP" changed
is "allowed: unsets" "${GONE-unset}" unset
is "sourced from its own dir" "$DIR" $tmp/a
is "PATH_add" "${path[1]}" $tmp/a/bin
envrc allow $tmp/a/b
cd $tmp/a/b/c
is "nested: inner one replaces outer" "$EB/${EA-unset}/$KEEP" b/unset/orig
is "status lists its variables" "$(envrc status | tail -1)" "set:     EB"
cd $tmp/a
is "nested: back to outer" "${EB-unset}/$EA" unset/a
cd $tmp/out
is "leave: previously unset is unset" "${EA-unset}/${DIR-unset}" unset/unset
is "leave: changed value restored" "$KEEP" orig
is "leave: unset var restored" "$GONE" here
is "leave: PATH restored" "$PATH" "$p0"
is "leave: var stays exported" "${(t)KEEP}" scalar-export

print 'export EA=edited' >> $tmp/a/.envrc
cd $tmp/a 2>/dev/null
is "edited file needs a new allow" "${EA-unset}" unset
envrc allow $tmp/a
is "re-allowed by dir path" "$EA" edited
envrc deny
is "deny unloads" "${EA-unset}" unset
is "deny removes the entry" "$(grep -c " $tmp/a/.envrc" $ENVRC_ALLOW_FILE)" 0
cd $tmp/out

# tmux-pane-env carried EA into a fresh shell: it counts as unset before.
envrc allow $tmp/a >/dev/null; cd $tmp/out
export EA=carried TMUX_PANE_ENV_APPLIED=(EA)
cd $tmp/a; cd $tmp/out
is "pane-env carried var is unset on leave" "${EA-unset}" unset

# Cost of the hook as chpwd runs it.
typeset -F SECONDS
t0=$SECONDS; for i in {1..50}; do cd $tmp/a/b/c; cd $tmp/a/b; done; t1=$SECONDS
for i in {1..50}; do cd $tmp/out; cd /; done; t2=$SECONDS
for i in {1..50}; do cd $tmp/a; cd $tmp/out; done; t3=$SECONDS
printf 'cost per cd (100 cds each): same .envrc %.3f ms, none %.3f ms, load/unload %.2f ms\n' \
  $(( (t1-t0)*10 )) $(( (t2-t1)*10 )) $(( (t3-t2)*10 ))
chpwd_functions=()

# sw -c copies the main worktree's .envrc (sw.carryDefault default).
if command -v fzf >/dev/null; then
  export GIT_CONFIG_GLOBAL=$tmp/gitconfig GIT_CONFIG_NOSYSTEM=1
  git config --global user.name test; git config --global user.email test@example.invalid
  git config --global commit.gpgsign false; git config --global init.defaultBranch main
  git init -q $tmp/seed && git -C $tmp/seed commit -q --allow-empty -m init
  git clone -q --bare $tmp/seed $tmp/r/.bare
  git -C $tmp/r/.bare worktree add -q ../main main
  git -C $tmp/r/.bare config sw.rebase false
  git -C $tmp/r/.bare config sw.carry none   # asked before: no first-time picker
  print 'export R=1' > $tmp/r/main/.envrc
  cd $tmp/r/main
  dir=$(bash $here/scripts/functions/sw.sh -c feat/y main </dev/null 2>$tmp/sw.err)
  is "sw -c prints the new worktree" "$dir" $tmp/r/feat-y
  is "sw -c copied .envrc" "$(<$tmp/r/feat-y/.envrc)" 'export R=1'
  is "a copy, not a link" "$([[ -L $tmp/r/feat-y/.envrc ]] && echo link || echo file)" file
  git config --global sw.carryDefault none
  dir=$(bash $here/scripts/functions/sw.sh -c feat/z main </dev/null 2>>$tmp/sw.err)
  is "sw.carryDefault=none: no copy" "$([[ -e $tmp/r/feat-z/.envrc ]] && echo copied || echo none)" none
  (( fail )) && cat $tmp/sw.err
else
  print "skipped sw carry: fzf not found"
fi

print "$pass passed, $fail failed"
(( fail == 0 ))
