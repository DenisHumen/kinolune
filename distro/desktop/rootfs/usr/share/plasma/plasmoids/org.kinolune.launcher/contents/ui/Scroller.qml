// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Templates as T

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// A thin mark in the margin of the popup: where in the list one is. It can be dragged.
T.ScrollBar {
    id: bar

    required property Flickable list

    parent: list.parent
    x: list.parent.width + 2
    y: list.y + 4
    width: 12
    height: list.height - 8
    minimumSize: 0.12
    visible: size < 0.999
    hoverEnabled: true

    contentItem: Item {
        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            width: bar.hovered || bar.pressed ? 6 : 4
            height: parent.height
            radius: width / 2
            color: Qt.alpha(Kirigami.Theme.textColor, bar.hovered || bar.pressed ? Look.otherMarks : Look.track)
        }
    }
}
