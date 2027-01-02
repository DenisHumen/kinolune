// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Effects

import org.kde.kirigami as Kirigami

// A drop of the panel over a bright line: seen through clear glass, soft behind matte, not at all
// behind solid.
Item {
    id: picture

    property int glass: 2
    readonly property bool dark: Kirigami.Theme.textColor.hslLightness > 0.5

    component Wall: Item {
        width: picture.width
        height: picture.height
        clip: true
        Rectangle {
            anchors.fill: parent
            color: Kirigami.ColorUtils.tintWithAlpha(Kirigami.Theme.backgroundColor, Kirigami.Theme.textColor, 0.05)
        }
        Rectangle {
            anchors.centerIn: parent
            anchors.horizontalCenterOffset: -parent.width * 0.06
            width: 20
            height: parent.height * 2
            rotation: 32
            antialiasing: true
            color: Qt.alpha(Kirigami.Theme.textColor, picture.dark ? 0.62 : 0.4)
        }
    }
    Item {
        id: round
        anchors.fill: parent
        layer.enabled: true
        layer.effect: MultiEffect {
            maskEnabled: true
            maskSource: mask
            maskThresholdMin: 0.5
            maskSpreadAtMin: 1
        }
        Wall {}
        Item {
            id: drop
            anchors.centerIn: parent
            width: parent.width - 48
            height: 44
            Item {
                anchors.fill: parent
                visible: picture.glass > 0
                layer.enabled: true
                layer.effect: MultiEffect {
                    maskEnabled: true
                    maskSource: dropMask
                    maskThresholdMin: 0.5
                    maskSpreadAtMin: 1
                }
                Wall {
                    // Clear glass moves what is behind it a little, matte makes a mist of it.
                    x: -drop.x + (picture.glass === 2 ? 9 : 0)
                    y: -drop.y
                    layer.enabled: true
                    layer.effect: MultiEffect {
                        blurEnabled: true
                        blurMax: picture.glass === 2 ? 6 : 40
                        blur: 1
                    }
                }
            }
            Rectangle {
                anchors.fill: parent
                radius: height / 2
                color: Qt.alpha(Kirigami.ColorUtils.tintWithAlpha(Kirigami.Theme.backgroundColor, Kirigami.Theme.textColor, picture.dark ? 0.07 : 0), [1, 0.78, 0.5][picture.glass])
                border.width: 1
                border.color: Qt.alpha(picture.dark ? Kirigami.Theme.textColor : "#000000", picture.dark ? 0.34 : 0.16)
            }
        }
    }
    Rectangle { id: mask; anchors.fill: parent; radius: 12; visible: false; layer.enabled: true }
    Item {
        id: dropMask
        width: drop.width
        height: drop.height
        visible: false
        layer.enabled: true
        Rectangle { anchors.fill: parent; radius: height / 2 }
    }
}
