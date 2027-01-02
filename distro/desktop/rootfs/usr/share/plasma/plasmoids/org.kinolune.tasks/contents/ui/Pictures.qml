// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Effects

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// What is in the windows of a program: pictures 240 wide side by side, a press brings one up.
// As many as the screen has room for; a program with more shows their names instead.
Item {
    id: pictures

    property var tasks
    property var words
    property int row: -1
    property var windows: []
    readonly property bool hovered: watch.hovered
    readonly property int room: Math.max(1, Math.floor((Screen.width - 48) / 260))
    readonly property bool few: windows.length <= room

    signal done

    implicitWidth: 16 + (few ? Math.max(1, windows.length) * 260 - 20 : 320)
    implicitHeight: 16 + (few ? 135 + 8 + 28 : windows.length * 32 - 4)

    function look() {
        if (row >= 0) {
            windows = tasks.windowsOf(row);
            if (windows.length === 0) {
                done();
            }
        } else {
            windows = []; // no window is filmed for a popup that is not there
        }
    }
    onRowChanged: look()
    Timer {
        id: fresh
        interval: 0
        onTriggered: pictures.look()
    }
    Connections {
        target: pictures.row >= 0 ? pictures.tasks : null
        function onWindowsChanged(row) { if (row === pictures.row) fresh.restart(); }
        function onRowsRemoved() { fresh.restart(); }
    }

    HoverHandler { id: watch }

    Row {
        x: 8
        y: 8
        spacing: 20
        visible: pictures.few
        Repeater {
            model: pictures.few ? pictures.windows.length : 0
            MouseArea {
                id: card
                required property int index
                readonly property var shown: pictures.windows[index] ?? null

                width: 240
                height: 135 + 8 + 28
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                onClicked: mouse => {
                    mouse.button === Qt.MiddleButton ? pictures.tasks.requestClose(shown.at) : pictures.tasks.show(shown);
                    if (mouse.button === Qt.LeftButton) {
                        pictures.done();
                    }
                }
                Accessible.role: Accessible.Button
                Accessible.name: shown?.title ?? ""

                Well {
                    anchors.fill: parent
                    anchors.margins: -8
                    radius: Look.cellRadius
                    hovered: card.containsMouse || shut.containsMouse
                    pressed: card.pressed
                }
                Item {
                    width: 240
                    height: 135
                    layer.enabled: true
                    layer.effect: MultiEffect {
                        maskEnabled: true
                        maskSource: round
                        maskThresholdMin: 0.5
                        maskSpreadAtMin: 1
                    }
                    Rectangle {
                        anchors.fill: parent
                        color: Qt.alpha(Kirigami.Theme.textColor, Look.rest)
                    }
                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 48
                        height: 48
                        visible: !(film.item?.ready ?? false)
                        source: pictures.row >= 0 ? pictures.tasks.data(pictures.tasks.makeModelIndex(pictures.row), 1) : ""
                    }
                    Loader {
                        id: film
                        anchors.fill: parent
                        Component.onCompleted: setSource("BackendPicture.qml", { window: card.shown?.id ?? "" })
                        readonly property string window: card.shown?.id ?? ""
                        onWindowChanged: if (item) item.window = window
                    }
                }
                Rectangle {
                    id: round
                    width: 240
                    height: 135
                    radius: Look.innerRadius
                    layer.enabled: true
                    visible: false
                }
                Rectangle {
                    width: 240
                    height: 135
                    radius: Look.innerRadius
                    color: "transparent"
                    border.width: 1
                    border.color: Qt.alpha(Kirigami.Theme.textColor, 0.10)
                }
                PanelText {
                    x: 2
                    y: 135 + 8 + 5
                    width: 240 - 4 - (shut.visible ? 30 : 0)
                    text: card.shown?.title ?? ""
                    font.weight: card.shown?.active ? Font.DemiBold : Font.Medium
                }
                MouseArea {
                    id: shut
                    x: 240 - 28
                    y: 135 + 8
                    width: 28
                    height: 28
                    hoverEnabled: true
                    visible: card.containsMouse || containsMouse
                    onClicked: pictures.tasks.requestClose(card.shown.at)
                    Accessible.role: Accessible.Button
                    Accessible.name: pictures.words("closeWindow", card.shown?.title ?? "")
                    Well {
                        anchors.fill: parent
                        radius: 8
                        hovered: parent.containsMouse
                        pressed: parent.pressed
                    }
                    Glyph { anchors.centerIn: parent; name: "close"; size: 16 }
                }
            }
        }
    }

    Column {
        x: 8
        y: 8
        visible: !pictures.few
        Repeater {
            model: pictures.few ? 0 : pictures.windows.length
            MouseArea {
                id: line
                required property int index
                readonly property var shown: pictures.windows[index] ?? null
                width: 320
                height: 32
                hoverEnabled: true
                onClicked: { pictures.tasks.show(shown); pictures.done(); }
                Well {
                    anchors.fill: parent
                    anchors.bottomMargin: 2
                    radius: 8
                    hovered: line.containsMouse
                    pressed: line.pressed
                }
                PanelText {
                    x: 10
                    width: 300
                    height: 30
                    role: "body"
                    text: line.shown?.title ?? ""
                    font.weight: line.shown?.active ? Font.DemiBold : Font.Normal
                }
            }
        }
    }
}
