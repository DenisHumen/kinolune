// SPDX-License-Identifier: MPL-2.0
//
// Programs of the panel (DSN-078): docs/design/os-v3/panel/README.md. Not built yet: it has nothing to
// show and hides itself, and the layout of the desktop leaves it out.
// Private modules, one Backend*.qml for each: org.kde.taskmanager. Instead of it: org.kde.plasma.icontasks with our widgets/tasks.svg.
import QtQuick

import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

PlasmoidItem {
    Plasmoid.status: PlasmaCore.Types.HiddenStatus
}
