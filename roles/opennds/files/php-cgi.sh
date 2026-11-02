#!/bin/sh
set -eu
script="${SCRIPT_FILENAME:-${1:-}}"
[ -n "$script" ] || { echo "Status: 500"; echo; exit 0; }
SCRIPT_FILENAME="$script"
REDIRECT_STATUS="${REDIRECT_STATUS:-1}"
export SCRIPT_FILENAME REDIRECT_STATUS
exec /usr/bin/php-cgi -d doc_root=
