// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// One line of a list in a popup: a sign or the picture of a program, a name, a second line, and at
// the right a tick, a sign or a few words.
Press {
    id: row

    property string title
    property string line
    property string news // at the right
    property string sign
    property var picture: null
    property bool chosen: false
    property string trailing // a sign at the right

    readonly property real end: tick.visible ? 32 : 12

    implicitHeight: line !== "" ? 48 : 40
    name: title
    description: [line, news].filter(t => t !== "").join(", ")

    Loader {
        id: head
        x: 8
        anchors.verticalCenter: parent.verticalCenter
        active: row.sign !== "" || row.picture !== null
        width: active ? (row.picture ? 24 : 20) : 0
        height: width
        sourceComponent: row.picture ? icon : glyph
    }
    Component { id: glyph; Glyph { name: row.sign; size: 20 } }
    Component { id: icon; Kirigami.Icon { source: row.picture } }

    Column {
        anchors.left: parent.left
        anchors.leftMargin: head.active ? (row.picture ? 44 : 40) : 12
        anchors.right: side.visible ? side.left : parent.right
        anchors.rightMargin: side.visible ? 12 : row.end
        anchors.verticalCenter: parent.verticalCenter
        PanelText { width: parent.width; text: row.title; font.weight: row.line !== "" ? Font.DemiBold : Font.Medium }
        PanelText { width: parent.width; role: "second"; text: row.line; visible: text !== "" }
    }
    PanelText {
        id: side
        anchors.right: parent.right
        anchors.rightMargin: tick.visible ? 34 : 8
        anchors.verticalCenter: parent.verticalCenter
        role: "second"
        visible: text !== ""
        text: row.news
        width: Math.min(implicitWidth, row.width * 0.5)
    }
    Glyph {
        id: tick
        anchors.right: parent.right
        anchors.rightMargin: 8
        anchors.verticalCenter: parent.verticalCenter
        visible: name !== ""
        name: row.chosen ? "check" : row.trailing
        size: row.chosen ? 18 : 16
    }
}
