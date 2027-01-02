// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import "places.js" as Places

// A small picture of a view for the settings: the lower edge of a screen with the plates of the
// view and a sign of every block. It is drawn from the data of the view, so a new view has its
// picture at once. Set source to the View.qml of the view, or view to a PanelView.
Item {
    id: picture

    property url source
    property PanelView view: null
    property color wall: Qt.alpha(Kirigami.Theme.textColor, 0.08)

    readonly property real wide: 1280 // the screen that is drawn
    readonly property real part: width / wide
    readonly property var placed: view ? Places.place(view, [
        { id: 1, role: "menu", sizes: [48], least: 48 }, { id: 2, role: "film", sizes: [264], least: 48 },
        { id: 3, role: "tasks", sizes: [256], least: 48 }, { id: 4, role: "state", sizes: [110], least: 48 },
        { id: 5, role: "clock", sizes: [160], least: 48 }, { id: 6, role: "tvmode", sizes: [136], least: 48 }
    ], wide - 16, 56, null) : null

    implicitWidth: 240
    implicitHeight: 72
    clip: true

    onSourceChanged: {
        const component = Qt.createComponent(source, Component.PreferSynchronous, picture);
        view = component.status === Component.Ready ? component.createObject(picture) : null;
    }
    Component.onCompleted: if (!view && source != "") sourceChanged()

    Rectangle {
        anchors.fill: parent
        radius: 10
        color: picture.wall
    }
    Item {
        x: 8 * picture.part + 4
        width: picture.wide - 16
        height: 56
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 8
        transformOrigin: Item.BottomLeft
        scale: (picture.width - 2 * x) / width

        FlatPlates {
            id: plates
            width: parent.width
            height: 56
            veil: Kirigami.Theme.backgroundColor
            edge: Qt.alpha(Kirigami.Theme.textColor, 0.3)
            Component.onCompleted: Qt.callLater(draw)
            function draw() {
                if (picture.placed) {
                    setDrops(Places.join(picture.placed.drops.map(d => [d.left, 0, d.right - d.left, 56, d.radiusLeft, d.radiusRight])), 0);
                }
            }
            Connections {
                target: picture
                function onPlacedChanged() { plates.draw(); }
            }
        }
        Repeater {
            model: picture.placed?.blocks ?? []
            Row {
                id: block
                required property var modelData
                readonly property bool many: modelData.role === "tasks"
                x: modelData.x + (many ? 8 : 10)
                height: 56
                spacing: 20
                Repeater {
                    model: block.many ? 5 : 1
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: block.many ? 32 : block.modelData.width - 20
                        height: block.many ? 32 : 24
                        radius: 9
                        color: Qt.alpha(Kirigami.Theme.textColor, block.modelData.role === "menu" || block.many ? 0.85 : 0.35)
                    }
                }
            }
        }
    }
}
