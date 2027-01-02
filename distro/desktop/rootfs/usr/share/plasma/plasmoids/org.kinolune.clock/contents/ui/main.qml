// SPDX-License-Identifier: MPL-2.0
//
// Clock and notices of the panel (DSN-078): docs/design/os-v3/panel/README.md. Not built yet: it has nothing to
// show and hides itself, and the layout of the desktop leaves it out.
// Private modules, one Backend*.qml for each: org.kde.notificationmanager. Instead of it: org.kde.plasma.digitalclock.
import QtQuick

import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

PlasmoidItem {
    Plasmoid.status: PlasmaCore.Types.HiddenStatus
}
