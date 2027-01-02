// SPDX-License-Identifier: MPL-2.0
//
// State of the panel (DSN-078): docs/design/os-v3/panel/README.md. Not built yet: it has nothing to
// show and hides itself, and the layout of the desktop leaves it out.
// Private modules, one Backend*.qml for each: plasma-pa, plasma-nm, bluedevil, powerdevil. Instead of it: org.kde.plasma.systemtray.
import QtQuick

import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

PlasmoidItem {
    Plasmoid.status: PlasmaCore.Types.HiddenStatus
}
