#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# In place of Kinolune, KCalc and System Settings a script that writes down what it was opened
# with, into /out/opened.log. A step of panel-shots.sh: "sh bash /tree/distro/desktop/tests/panel/opened.sh".
set -euo pipefail
own="${HOME}/.local/share/applications"
mkdir -p "${own}"
printf '#!/bin/sh\necho "$@" >> /out/opened.log\n' > "${HOME}/opened"
chmod +x "${HOME}/opened"
for id in app.kinolune:%U org.kde.kcalc:org.kde.kcalc systemsettings:systemsettings; do
    sed "s|^Exec=.*|Exec=${HOME}/opened ${id#*:}|; /^DBusActivatable/d" "/usr/share/applications/${id%%:*}.desktop" > "${own}/${id%%:*}.desktop"
done
kbuildsycoca6 > /dev/null 2>&1
