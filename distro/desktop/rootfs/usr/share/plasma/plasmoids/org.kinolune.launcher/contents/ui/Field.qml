// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Window

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// The search field: 44 high, its ring is always there because it always gets the letters.
Item {
    id: field

    property alias text: input.text
    property alias input: input
    property string hint
    property string clearName
    readonly property bool stop: true

    signal keyed(var event)

    height: 44

    Rectangle {
        anchors.fill: parent
        radius: Look.innerRadius
        color: Qt.alpha(Kirigami.Theme.textColor, Look.rest)
    }
    Rectangle {
        anchors.fill: parent
        anchors.margins: -2
        radius: Look.innerRadius + 2
        color: "transparent"
        border.width: 2
        border.color: input.activeFocus ? Kirigami.Theme.textColor : "transparent"
    }
    Glyph {
        x: 14
        anchors.verticalCenter: parent.verticalCenter
        name: "search"
    }
    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.IBeamCursor
        onPressed: mouse => {
            input.forceActiveFocus();
            mouse.accepted = false;
        }
    }
    TextInput {
        id: input
        anchors { left: parent.left; leftMargin: 46; right: parent.right; rightMargin: 48; top: parent.top; bottom: parent.bottom }
        focus: true
        Keys.onPressed: event => field.keyed(event)
        activeFocusOnTab: true
        clip: true
        verticalAlignment: TextInput.AlignVCenter
        color: Kirigami.Theme.textColor
        selectionColor: Kirigami.Theme.highlightColor
        selectedTextColor: Kirigami.Theme.highlightedTextColor
        selectByMouse: true
        font.family: Kirigami.Theme.defaultFont.family
        font.pixelSize: 15
        maximumLength: 200
        inputMethodHints: Qt.ImhNoPredictiveText
        cursorDelegate: Rectangle {
            id: caret
            width: 2
            color: Kirigami.Theme.textColor
            visible: input.activeFocus && on
            property bool on: true
            // Only while the menu is open and the field waits.
            Timer {
                interval: 500
                repeat: true
                running: input.activeFocus && input.Window.active
                onRunningChanged: caret.on = true
                onTriggered: caret.on = !caret.on
            }
        }
        Accessible.role: Accessible.EditableText
        Accessible.name: field.hint
        Accessible.searchEdit: true

        PanelText {
            anchors { left: parent.left; leftMargin: 6; right: parent.right; verticalCenter: parent.verticalCenter }
            visible: input.length === 0 && input.preeditText === ""
            role: "second"
            font.pixelSize: 15
            lineHeight: 20
            text: field.hint
        }
    }
    Plain {
        anchors { right: parent.right; rightMargin: 4; verticalCenter: parent.verticalCenter }
        visible: input.length > 0
        activeFocusOnTab: false
        sign: "close"
        height: 36
        width: 36
        name: field.clearName
        onActivated: {
            input.clear();
            input.forceActiveFocus();
        }
    }
}
