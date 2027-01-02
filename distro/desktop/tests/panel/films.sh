#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The files the app writes for the panel (clients/flutter/app/lib/platform/desktop_panel.dart),
# with open films of Blender Studio: films.sh ru|uk|en [COUNT] [shown|off|child]. A step of
# panel-shots.sh: "sh bash /tree/distro/desktop/tests/panel/films.sh ru 3".
set -euo pipefail
lang="${1:-ru}" count="${2:-3}" slot="${3:-shown}"
art=/tree/clients/flutter/app/assets/demo-films
state="${XDG_STATE_HOME:-${HOME}/.local/state}/kinolune"
mkdir -p "${state}"
case "${lang}" in ru) line="С1 · Э2" ;; uk) line="С1 · Е2" ;; *) line="S1 · E2" ;; esac
titles=(
    "{\"id\":\"a1\",\"title\":\"Sintel\",\"line\":null,\"part\":0.46,\"minutes\":8,\"picture\":\"${art}/sintel-backdrop.jpg\",\"link\":\"kinolune://play/a1\"}"
    "{\"id\":\"a2\",\"title\":\"Caminandes\",\"line\":\"${line}\",\"part\":0.62,\"minutes\":1,\"picture\":\"${art}/caminandes-s1e2.jpg\",\"link\":\"kinolune://play/a2\"}"
    "{\"id\":\"a3\",\"title\":\"Tears of Steel\",\"line\":null,\"part\":0.27,\"minutes\":9,\"picture\":\"${art}/tears-of-steel-backdrop.jpg\",\"link\":\"kinolune://play/a3\"}"
)
put() { printf '%s\n' "$2" > "${state}/.$1" && mv "${state}/.$1" "${state}/$1"; } # as the app does
put panel.json "{\"version\":1,\"slot\":\"${slot}\",\"library\":\"ready\"}"
if ((count == 0)); then
    rm -f "${state}/continue.json"
else
    put continue.json "{\"version\":1,\"titles\":[$(IFS=,; echo "${titles[*]:0:count}")]}"
fi
