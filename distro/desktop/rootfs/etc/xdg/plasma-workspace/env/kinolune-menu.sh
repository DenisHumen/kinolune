# SPDX-License-Identifier: MPL-2.0
# shellcheck shell=sh
# Once for a person from before /usr/lib/environment.d/50-kinolune-menu.conf: the list of programs
# that TV mode made from the menu of another desktop goes away, Plasma makes its own.
if [ ! -e "${XDG_STATE_HOME:-$HOME/.local/state}/kinolune-session/menu" ]; then
    rm -f "${XDG_CACHE_HOME:-$HOME/.cache}"/ksycoca6*
    mkdir -p "${XDG_STATE_HOME:-$HOME/.local/state}/kinolune-session"
    : > "${XDG_STATE_HOME:-$HOME/.local/state}/kinolune-session/menu"
fi
