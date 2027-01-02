// SPDX-License-Identifier: MPL-2.0
//
// Our C++ module (distro/desktop/panel/programs): without it there are no badges, no Meta+number
// and no actions of programs in the menu, and the list goes on.
import QtQuick

import org.kinolune.programs

QtObject {
    id: root

    signal asked(int place)

    readonly property var said: badges.programs
    readonly property var info: ProgramInfo
    readonly property Badges badges: Badges {}
    readonly property ProgramKeys keys: ProgramKeys {
        onAsked: place => root.asked(place)
    }
}
