#!/usr/bin/env bash
#
# Runs tmux-suspend.sh against copies of the installed plugins
# (lib/test-home.sh): pristine, without resume.sh, and with the plugin's
# script dir renamed. Needs rsync, tmux.
#
#   tmux-suspend.test.sh

# shellcheck source=lib/test-home.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/test-home.sh"
p=.tmux/plugins/tmux-suspend

fresh; run tmux-suspend.sh
check "$((rc == 0))" "pristine plugin verifies"

fresh; rm "$home/$p/scripts/resume.sh"; run tmux-suspend.sh
check "$([[ $rc == 1 && "$out" == "tmux-suspend's resume.sh is missing"* ]] && echo 1)" "a missing resume.sh fails"

fresh; mv "$home/$p/scripts" "$home/$p/bin"; sed -i '' 's#/scripts/#/bin/#g' "$home/$p/suspend.tmux"; run tmux-suspend.sh
check "$([[ $rc == 1 && "$out" == "prefix C-b does not run tmux-suspend's suspend.sh"* ]] && echo 1)" "moved plugin scripts fail"

done_tests
