// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Effects

import org.kde.kirigami as Kirigami

Item {
    id: root

    property bool isCurrent: true
    property string name
    property string userName
    property string avatarPath
    property string iconSource
    property bool needsPassword
    property var vtNumber
    property bool constrainText: true
    property alias nameFontSize: label.font.pointSize
    property real fontSize: Kirigami.Theme.defaultFont.pointSize + 2
    property real faceSize: 96

    readonly property bool softwareRendering: GraphicsInfo.api === GraphicsInfo.Software
    // Plasma gives a picture of its own when the person has none, or when the name
    // is still to be typed. We draw the first letter, or a plain icon.
    readonly property bool stockFace: avatarPath.startsWith("qrc:")
    readonly property bool person: name !== "" && (userName !== "" || !stockFace)
    readonly property bool hasFace: face.status === Image.Ready
    readonly property real size: isCurrent ? faceSize : faceSize * 0.75

    signal clicked()

    opacity: isCurrent ? 1 : 0.6

    Behavior on opacity {
        NumberAnimation { duration: Kirigami.Units.shortDuration }
    }

    Item {
        id: disc

        anchors.horizontalCenter: parent.horizontalCenter
        y: (root.faceSize - height) / 2
        width: root.size
        height: root.size

        Rectangle {
            anchors.fill: parent
            radius: width / 2
            color: Look.disc
        }

        Text {
            anchors.centerIn: parent
            visible: !root.hasFace && root.person
            text: root.name.trim().charAt(0).toUpperCase()
            textFormat: Text.PlainText
            color: Look.text
            font.family: Kirigami.Theme.defaultFont.family
            font.pixelSize: root.size * 0.42
            font.weight: Font.DemiBold
        }

        Kirigami.Icon {
            anchors.centerIn: parent
            visible: !root.hasFace && !root.person
            source: "user-symbolic"
            color: Look.text
            isMask: true
            width: 40
            height: 40
        }

        Image {
            id: face
            anchors.fill: parent
            source: root.stockFace ? "" : root.avatarPath
            sourceSize: Qt.size(root.faceSize * Screen.devicePixelRatio, root.faceSize * Screen.devicePixelRatio)
            fillMode: Image.PreserveAspectCrop
            // Without 3D there is no mask, a square picture is better than none.
            visible: root.softwareRendering
        }

        Rectangle {
            id: mask
            anchors.fill: parent
            radius: width / 2
            visible: false
            layer.enabled: !root.softwareRendering
        }

        MultiEffect {
            anchors.fill: parent
            visible: root.hasFace && !root.softwareRendering
            source: face
            maskEnabled: true
            maskSource: mask
            maskThresholdMin: 0.5
            maskSpreadAtMin: 1
        }

        Rectangle {
            anchors.fill: parent
            radius: width / 2
            color: "transparent"
            border.width: root.activeFocus ? 2 : 1
            border.color: root.activeFocus ? Look.text : Look.edge
        }
    }

    Text {
        id: label
        anchors.top: parent.top
        anchors.topMargin: root.faceSize + 12
        anchors.horizontalCenter: parent.horizontalCenter
        width: root.constrainText ? parent.width : Math.min(implicitWidth, 320)
        text: root.name
        textFormat: Text.PlainText
        color: Look.text
        font.family: Kirigami.Theme.defaultFont.family
        font.pointSize: root.constrainText ? root.fontSize : root.fontSize * 1.38
        font.weight: Font.DemiBold
        horizontalAlignment: Text.AlignHCenter
        wrapMode: root.constrainText ? Text.Wrap : Text.NoWrap
        maximumLineCount: root.constrainText ? 2 : 1
        elide: Text.ElideRight
    }

    MouseArea {
        anchors.fill: parent
        cursorShape: root.constrainText ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: root.clicked()
    }

    Keys.onSpacePressed: clicked()
    Accessible.role: Accessible.Button
    Accessible.name: name
    Accessible.onPressAction: clicked()
}
