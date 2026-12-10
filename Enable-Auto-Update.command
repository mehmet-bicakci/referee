#!/bin/zsh
set -eu

typeset source_dir="${0:A:h}/Index Tools/Source"
for python in /usr/local/bin/python3 /opt/homebrew/bin/python3 /usr/bin/python3; do
    if [[ -x "$python" ]] && "$python" -I -c 'import sys; sys.exit(sys.version_info < (3, 9))'; then
        exec "$python" -I "$source_dir/install_watcher.py" "$@"
    fi
done
print -u2 'Python 3.9 or newer is required.'
exit 1
