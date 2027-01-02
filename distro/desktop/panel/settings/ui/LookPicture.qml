// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.glass
import org.kinolune.panel

// The desktop in the dark or the light look, whatever look this page itself has now.
Item {
    id: picture

    property bool dark: true
    property var wallpaper: null // {dark, light}

    Kirigami.Theme.inherit: false
    Kirigami.Theme.textColor: dark ? "#F4F4F5" : "#1A1A1B"
    Kirigami.Theme.backgroundColor: dark ? "#141416" : "#FDFDFF"

    Rounded {
        anchors.fill: parent
        ViewPicture {
            anchors.fill: parent
            views: PanelSettings.views
            viewId: PanelSettings.view
            glass: PanelSettings.matter
            wallpaper: (picture.dark ? picture.wallpaper?.dark : picture.wallpaper?.light) ?? ""
        }
        Rectangle {
            // A window.
            x: parent.width * 0.27
            y: -12
            width: parent.width * 0.46
            height: parent.height * 0.72
            radius: 8
            color: Kirigami.Theme.backgroundColor
            border.width: 1
            border.color: Qt.alpha(Kirigami.Theme.textColor, 0.16)
            Column {
                x: 14
                y: 28
                spacing: 8
                Repeater {
                    model: [0.62, 0.5, 0.56]
                    Rectangle {
                        required property real modelData
                        width: picture.width * 0.46 * modelData
                        height: 5
                        radius: 2.5
                        color: Qt.alpha(Kirigami.Theme.textColor, 0.34)
                    }
                }
            }
        }
    }
}
