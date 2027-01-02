// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid

// The button without our module. "root" is main.qml.
MouseArea {
    implicitWidth: 48
    implicitHeight: 48
    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: Plasmoid.metaData.name
    Accessible.onPressAction: clicked(null)
    onClicked: root.expanded = !root.expanded
    Kirigami.Icon {
        anchors.centerIn: parent
        width: 48
        height: 48
        source: Plasmoid.icon
    }
}
