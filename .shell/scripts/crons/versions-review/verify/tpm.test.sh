#!/usr/bin/env bash
#
# Runs tpm.sh against copies of the installed plugins (lib/test-home.sh):
# pristine, with a listed plugin not installed, and with tpm's clean binding
# script gone. Needs rsync, tmux.
#
#   tpm.test.sh

# shellcheck source=lib/test-home.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/test-home.sh"

fresh; run tpm.sh
check "$((rc == 0))" "pristine plugins verify"

fresh; rm -rf "$home/.tmux/plugins/tmux-continuum"; run tpm.sh
check "$([[ $rc == 1 && "$out" == "a plugin in .tmux.conf is not installed"* && "$out" == *tmux-continuum* ]] && echo 1)" "a missing plugin fails with its name"

fresh; rm "$home/.tmux/plugins/tpm/bindings/clean_plugins"; run tpm.sh
check "$([[ $rc == 1 && "$out" == "a tpm key runs no existing tpm script"* ]] && echo 1)" "a missing tpm script fails"

done_tests
