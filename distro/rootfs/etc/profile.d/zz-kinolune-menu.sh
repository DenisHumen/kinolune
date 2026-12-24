# SPDX-License-Identifier: MPL-2.0
# Kinolune OS (DIST-039): after a log-in, one line tells how to open the
# management in this terminal: the command menu. The name starts with zz to
# come after lang.sh, which sets the language.
# shellcheck shell=sh
case $- in
*i*)
    if [ -t 1 ] && [ -z "${KINOLUNE_MENU_HINT:-}" ]; then
        export KINOLUNE_MENU_HINT=1
        case "${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}" in
        ru*[Uu][Tt][Ff]*) cat /usr/share/kinolune-os/screen/hint.ru ;;
        uk*[Uu][Tt][Ff]*) cat /usr/share/kinolune-os/screen/hint.uk ;;
        *) cat /usr/share/kinolune-os/screen/hint.en ;;
        esac 2>/dev/null
        echo
    fi
    ;;
esac
