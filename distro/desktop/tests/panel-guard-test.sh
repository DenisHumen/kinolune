#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The guard of the panel (DSN-079) on files of its own: when the panel goes back to KDE and when
# not. A second, no VM, no Plasma.  distro/desktop/tests/panel-guard-test.sh
set -euo pipefail
guard="$(cd "$(dirname "$0")/../rootfs" && pwd)/usr/libexec/kinolune/kinolune-panel-guard"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT
mkdir -p "${T}/config" "${T}/run" "${T}/bin"
printf '#!/bin/sh\n' > "${T}/bin/logger"
chmod +x "${T}/bin/logger"
export XDG_CONFIG_HOME="${T}/config" XDG_RUNTIME_DIR="${T}/run" PATH="${T}/bin:${PATH}" KINOLUNE_PANEL_PACKAGE="${T}/package"
file="${T}/config/plasma-org.kde.plasma.desktop-appletsrc"
fail=0
is() { # is PLUGIN WHAT
    grep -qx "plugin=$1" "${file}" || { echo "FAIL: $2"; fail=1; }
}
new() { printf '[Containments][2]\nlocation=4\nplugin=org.kinolune.panel\n\n[Containments][2][Applets][3]\nplugin=org.kinolune.tvmode\n' > "${file}"; rm -f "${T:?}/run/"*; echo '{}' > "${T}/package"; }
new; "${guard}" check; is org.kinolune.panel "a panel in order was taken away"
rm "${T}/package"; "${guard}" check; is org.kde.panel "a panel that is gone stays in the settings"
is org.kinolune.tvmode "the applets were touched"
new; SERVICE_RESULT=success "${guard}" crash; SERVICE_RESULT=success "${guard}" crash; is org.kinolune.panel "a usual end counts as a crash"
new; SERVICE_RESULT=core-dump "${guard}" crash; is org.kinolune.panel "one crash was enough"
SERVICE_RESULT=core-dump "${guard}" crash; is org.kde.panel "two crashes were not enough"
"${guard}" back; is org.kinolune.panel "our panel does not come back"
new; echo $(($(date +%s) - 300)) > "${T}/run/kinolune-panel-crashes"
SERVICE_RESULT=signal "${guard}" crash; is org.kinolune.panel "a crash long ago counts"
rm "${file}"; "${guard}" check; SERVICE_RESULT=signal "${guard}" crash
[[ ! -e "${file}" ]] || { echo "FAIL: the guard made settings of a person who has none"; fail=1; }
((fail)) || echo "The guard of the panel is right"
exit "${fail}"
