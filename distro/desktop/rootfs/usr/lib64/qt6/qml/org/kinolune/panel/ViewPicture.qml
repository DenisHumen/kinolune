// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

// A small picture of a view for the settings: the lower part of a screen with its wallpaper, and the
// panel on it in the colours of this place. Places, plates and motion are those of the panel itself
// (PanelHost), so a new view has its picture at once, and play() shows how the panel gets there.
Item {
    id: picture

    required property var views // of PanelSettings
    required property string viewId
    property url wallpaper
    property int glass: 2 // 2 clear, 1 matte, 0 solid
    property real corner: 12
    property real pace: 1

    readonly property real wide: 760 // the screen that is drawn: a small one, so that the panel is seen
    readonly property real part: width / wide
    readonly property int programs: 4

    implicitWidth: 320
    implicitHeight: 112

    // From another view to this one.
    function play(from: string) {
        if (from === viewId || Kirigami.Units.longDuration <= 1 || host.moving) {
            return;
        }
        host.ready = false;
        host.chosen = from;
        host.settle();
        host.ready = true;
        host.chosen = viewId;
    }

    Kirigami.ShadowedRectangle {
        id: wall
        anchors.fill: parent
        radius: picture.corner
        color: Kirigami.ColorUtils.tintWithAlpha(Kirigami.Theme.backgroundColor, Kirigami.Theme.textColor, 0.06)
    }
    Item {
        anchors.fill: parent
        layer.enabled: true
        layer.smooth: true
        layer.textureSize: Qt.size(width * Screen.devicePixelRatio * 2, height * Screen.devicePixelRatio * 2)
        clip: true

        Image {
            // The whole screen stands above the lower edge of the picture.
            anchors.bottom: parent.bottom
            width: parent.width
            height: width * 9 / 16
            source: picture.wallpaper
            sourceSize: Qt.size(Math.ceil(width * Screen.devicePixelRatio), 0)
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
        }
        PanelHost {
            id: host

            width: picture.wide - 16
            height: 56
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 8 * picture.part
            x: 8 * picture.part
            transformOrigin: Item.BottomLeft
            scale: picture.part

            picture: true
            pictured: picture.glass
            pace: picture.pace
            choices: picture.views
            chosen: picture.viewId

            Repeater {
                id: blocks
                model: ["menu", "film", "tasks", "state", "clock", "tvmode"]
                Item {
                    id: block

                    required property string modelData
                    required property int index
                    // What PanelHost writes.
                    property int level
                    property real room
                    property bool low
                    property var view: null
                    property var shape: null
                    readonly property real cell: shape?.cellWidth ?? 48
                    readonly property var sizes: [({
                        menu: 48, film: 120, tasks: picture.programs * ((view?.cellWidth ?? 48) + 4) - 4, state: 82, clock: 100, tvmode: 48
                    })[modelData]]
                    onSizesChanged: host.tell()

                    z: 1
                    height: 56

                    Rectangle {
                        // The plate that the film and TV mode have at rest.
                        visible: block.modelData === "film" || block.modelData === "tvmode"
                        anchors.fill: parent
                        anchors.topMargin: 4
                        anchors.bottomMargin: 4
                        radius: block.shape?.cellRadius ?? 16
                        color: Qt.alpha(Kirigami.Theme.textColor, Look.rest * (block.shape?.wells ?? 1))
                    }
                    Glyph {
                        anchors.centerIn: parent
                        visible: block.modelData === "menu" || block.modelData === "tvmode"
                        name: block.modelData === "menu" ? "launcher" : "television"
                        size: 24
                    }
                    Item {
                        visible: block.modelData === "film"
                        anchors.fill: parent
                        Rectangle {
                            x: 6
                            y: 10
                            width: 64
                            height: 36
                            radius: Math.min(18, block.shape?.pictureRadius ?? 10)
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0; color: "#3A3A42" }
                                GradientStop { position: 1; color: "#8F949F" }
                            }
                        }
                        Ring { x: parent.width - 42; y: 10; progress: 0.45 }
                    }
                    Repeater {
                        model: block.modelData === "tasks" ? picture.programs : 0
                        Item {
                            required property int index
                            x: block.width / 2 + (index - picture.programs / 2) * (block.cell + 4) + 2
                            width: block.cell
                            height: 56
                            Rectangle {
                                anchors.fill: parent
                                anchors.topMargin: 4
                                anchors.bottomMargin: 4
                                visible: parent.index === 1
                                radius: block.shape?.cellRadius ?? 16
                                color: Qt.alpha(Kirigami.Theme.textColor, Look.inUse(Kirigami.Theme.textColor))
                            }
                            Rectangle {
                                anchors.horizontalCenter: parent.horizontalCenter
                                y: 8
                                width: 34
                                height: 34
                                radius: 9
                                color: Qt.alpha(Kirigami.Theme.textColor, parent.index === 1 ? 0.95 : 0.55)
                            }
                            Rectangle {
                                anchors.horizontalCenter: parent.horizontalCenter
                                y: 45
                                visible: parent.index < 2
                                width: parent.index === 1 ? 18 : 8
                                height: 4
                                radius: 2
                                color: Kirigami.Theme.textColor
                            }
                        }
                    }
                    Row {
                        visible: block.modelData === "state"
                        anchors.centerIn: parent
                        spacing: 14
                        Glyph { name: "volume"; size: 20 }
                        Glyph { name: "wired"; size: 20 }
                    }
                    PanelText {
                        visible: block.modelData === "clock"
                        anchors.centerIn: parent
                        role: "clock"
                        text: Qt.formatTime(new Date(), "HH:mm")
                    }
                }
            }
            function tell() {
                const all = [];
                for (let i = 0; i < blocks.count; i++) {
                    const block = blocks.itemAt(i);
                    if (block) {
                        all.push({ id: i + 1, role: block.modelData, sizes: block.sizes, least: 48, item: block });
                    }
                }
                host.blocks = all;
            }
            Component.onCompleted: tell()
        }
    }
    Accessible.ignored: true
}
