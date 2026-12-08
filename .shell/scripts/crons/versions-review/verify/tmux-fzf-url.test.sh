#!/usr/bin/env bash
#
# Runs tmux-fzf-url.sh against copies of the installed plugins
# (lib/test-home.sh): pristine, with a pinned xre that differs from bin/xre,
# with bin/xre gone, and without the plugin's test source guard. Needs rsync,
# tmux.
#
#   tmux-fzf-url.test.sh

# shellcheck source=lib/test-home.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/test-home.sh"
p=.tmux/plugins/tmux-fzf-url
reinstall="xre must be re-installed by hand after verifying its release digest"

fresh; run tmux-fzf-url.sh
check "$((rc == 0))" "pristine plugin verifies"

fresh; sed -i '' 's/^XRE_VERSION=.*/XRE_VERSION="9.9.9"/' "$home/$p/fzf-url.sh"; run tmux-fzf-url.sh
check "$([[ $rc == 1 && "$out" == "$reinstall"* && "$out" == *9.9.9* ]] && echo 1)" "a new pinned xre fails, asking for a manual install"

fresh; rm "$home/$p/bin/xre"; run tmux-fzf-url.sh
check "$([[ $rc == 1 && "$out" == "$reinstall"* && "$out" == *missing* ]] && echo 1)" "a missing xre fails the same way"

fresh; sed -i '' 's/__FZF_URL_TESTING/__GONE/g' "$home/$p/fzf-url.sh"; run tmux-fzf-url.sh
check "$([[ $rc == 1 && "$out" == *"source guard"* ]] && echo 1)" "a missing source guard fails instead of running the plugin"

done_tests
