#!/bin/bash
set -euo pipefail

if [[ $# == 0 ]]; then
    target=''
elif [[ $# == 1 && -n "$1" ]]; then
    target=$1
else
    printf '%s\n' 'Можно указать один путь к Swift Quit.app.' >&2
    exit 1
fi

if ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
    printf '%s\n' 'Для этой команды требуется Python 3 из Apple Command Line Tools (xcode-select --install).' >&2
    exit 1
fi
