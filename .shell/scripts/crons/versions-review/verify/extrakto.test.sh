#!/usr/bin/env bash
#
# Runs extrakto.sh against copies of the installed plugins (lib/test-home.sh):
# pristine, then with a config option the plugin no longer reads, then with a
# broken extractor. Needs rsync, tmux, python3.
#
#   extrakto.test.sh

# shellcheck source=lib/test-home.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/test-home.sh"
p=.tmux/plugins/extrakto

fresh; run extrakto.sh
check "$((rc == 0))" "pristine plugin verifies"

fresh; sed -i '' 's/@extrakto_popup_size/@extrakto_gone/g' "$home/$p/scripts/open.sh"; run extrakto.sh
check "$((rc == 1))" "a vanished option fails"
check "$([[ "$out" == "extrakto no longer reads an option .tmux.conf sets"* && "$out" == *@extrakto_popup_size* ]] && echo 1)" "the reason and option name are given"

fresh; printf 'raise SystemExit(0)\n' >"$home/$p/extrakto.py"; run extrakto.sh
check "$([[ $rc == 1 && "$out" == "extrakto.py --all no longer extracts a path"* ]] && echo 1)" "a broken extractor fails"

run extrakto.sh not-a-sha
check "$((rc == 2))" "a bad version argument fails"

done_tests
