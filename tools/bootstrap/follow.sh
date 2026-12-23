#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Proves on a clean Linux or macOS that the bootstrap's own advice is enough
# (REPO-008): runs it, does exactly what it prints, runs it again — until the
# machine is ready. For throwaway machines (bootstrap.yml): it uses sudo.
#
#   tools/bootstrap/follow.sh [bootstrap.sh arguments…]
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
[ "${KINOLUNE_THROWAWAY_MACHINE:-}" = 1 ] || {
    echo "follow.sh installs system packages; set KINOLUNE_THROWAWAY_MACHINE=1 on a throwaway machine" >&2
    exit 2
}
# `sudo apt-get install -y` must not ask anything.
export DEBIAN_FRONTEND=noninteractive NONINTERACTIVE=1
log="$(mktemp)"
trap 'rm -f "$log"' EXIT
for round in 1 2 3; do
    echo "== bootstrap, round $round"
    PATH="$HOME/.cargo/bin:$HOME/.local/bin:$PATH"
    if tools/bootstrap/bootstrap.sh "$@" 2>&1 | tee "$log"; then exit 0; fi
    # The commands of the closing list; advice in words is for people.
    # -E: the sed of macOS has no `\|`.
    sed -nE '/^bootstrap: some checks failed/,$s/^  - ((sudo|curl|brew) .*)$/\1/p' "$log" >"$log.todo"
    [ -s "$log.todo" ] || break
    while IFS= read -r command <&3; do
        echo "== \$ $command"
        bash -euo pipefail -c "$command"
    done 3<"$log.todo"
done
echo "the bootstrap did not get the machine ready" >&2
exit 1
