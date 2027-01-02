// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Window

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// The picture of a film or the cover of an album; a sign until there is one.
Item {
    id: picture

    property url source
    property string sign: "movie"
    property real signSize: 20
    property real radius: Look.pictureRadius

    Rectangle {
        anchors.fill: parent
        radius: picture.radius
        color: Qt.alpha(Kirigami.Theme.textColor, 0.12)
        visible: image.status !== Image.Ready
        Glyph {
            anchors.centerIn: parent
            name: picture.sign
            size: picture.signSize
        }
    }
    Kirigami.ShadowedImage {
        id: image
        anchors.fill: parent
        visible: status === Image.Ready
        radius: picture.radius
        color: "transparent"
        source: picture.source
        fillMode: Image.PreserveAspectCrop
        sourceSize: Qt.size(Math.round(width * Screen.devicePixelRatio), Math.round(height * Screen.devicePixelRatio))
        asynchronous: true
        border.width: 1
        border.color: Qt.rgba(0.96, 0.96, 0.96, 0.10) // over a picture, the same in both themes
    }
}
