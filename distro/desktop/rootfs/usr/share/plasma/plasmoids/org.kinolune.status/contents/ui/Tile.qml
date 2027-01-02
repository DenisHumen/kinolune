// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// A switch with a page behind it: the disc turns it on and off, the rest opens the page.
Press {
    id: tile

    property string sign
    property string title
    property string line
    property bool on: false
    property bool switches: true
    property bool arrow: false
    property string switchName: title

    signal switched

    implicitHeight: 56
    well.raised: true
    name: title
    description: line

    Press {
        id: disc
        x: 10
        anchors.verticalCenter: parent.verticalCenter
        width: 36
        height: 36
        radius: 18
        grow: 8
        activeFocusOnTab: tile.switches
        checkable: true
        checked: tile.on
        name: tile.switchName
        well.raised: true
        well.filled: tile.on
        well.opacity: tile.on && containsPress ? 0.8 : 1
        onActivated: tile.switches ? tile.switched() : tile.activated()
        Accessible.ignored: !tile.switches
        Glyph {
            anchors.centerIn: parent
            name: tile.sign
            size: 20
            color: tile.on ? Kirigami.Theme.backgroundColor : Kirigami.Theme.textColor
        }
    }
    Column {
        anchors.left: disc.right
        anchors.leftMargin: 10
        anchors.right: parent.right
        anchors.rightMargin: tile.arrow ? 38 : 8
        anchors.verticalCenter: parent.verticalCenter
        PanelText { width: parent.width; text: tile.title }
        PanelText { width: parent.width; role: "second"; text: tile.line; visible: text !== "" }
    }
    Glyph {
        anchors.right: parent.right
        anchors.rightMargin: 12
        anchors.verticalCenter: parent.verticalCenter
        visible: tile.arrow
        name: "chevron-right"
        size: 16
    }
}
