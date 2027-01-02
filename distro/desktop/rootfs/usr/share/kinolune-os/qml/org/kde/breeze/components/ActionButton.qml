// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts
import QtQuick.Templates as T

import org.kde.kirigami as Kirigami

// "Sleep", "Restart" and the others: a capsule with an icon and a word below the
// card, and a large tile on the leave screen, which asks for large icons.
// The one in focus is light with dark text, as in the app.
T.AbstractButton {
    id: root

    readonly property bool tile: icon.width >= Kirigami.Units.iconSizes.huge
    readonly property color ink: activeFocus ? Look.onAccent : Look.text
    readonly property int inner: tile ? 16 : 18

    font.family: Kirigami.Theme.defaultFont.family
    font.pointSize: Kirigami.Theme.defaultFont.pointSize + 1
    font.weight: Font.Medium
    icon.width: 18
    icon.height: 18
    hoverEnabled: true
    leftPadding: inner
    rightPadding: inner
    topPadding: tile ? 16 : 0
    bottomPadding: topPadding
    implicitWidth: tile ? 176 : Math.ceil(content.implicitWidth) + 2 * inner
    implicitHeight: tile ? 136 : 44
    scale: down ? 0.97 : 1

    Behavior on scale {
        NumberAnimation { duration: Look.quick; easing.type: Easing.OutCubic }
    }

    Kirigami.MnemonicData.enabled: enabled && visible
    Kirigami.MnemonicData.controlType: Kirigami.MnemonicData.SecondaryControl
    Kirigami.MnemonicData.label: text

    Shortcut {
        // Only for a letter that the translation has chosen itself.
        enabled: /&[^&]/.test(root.text)
        sequence: root.Kirigami.MnemonicData.sequence
        onActivated: root.click()
    }

    background: Rectangle {
        radius: root.tile ? 24 : height / 2
        color: root.activeFocus ? Look.text : root.hovered ? Look.disc : Look.plate
        border.width: root.activeFocus ? 0 : 1
        border.color: Look.edge

        Behavior on color {
            ColorAnimation { duration: Look.quick }
        }
    }

    contentItem: GridLayout {
        id: content
        flow: root.tile ? GridLayout.TopToBottom : GridLayout.LeftToRight
        rows: root.tile ? 2 : 1
        columns: root.tile ? 1 : 2
        rowSpacing: 10
        columnSpacing: 10

        Kirigami.Icon {
            source: root.icon.name
            color: root.ink
            isMask: true
            Layout.preferredWidth: root.tile ? 32 : 18
            Layout.preferredHeight: Layout.preferredWidth
            Layout.alignment: root.tile ? Qt.AlignHCenter | Qt.AlignBottom : Qt.AlignVCenter
            Layout.fillHeight: root.tile
        }

        Text {
            text: root.Kirigami.MnemonicData.richTextLabel
            textFormat: Text.StyledText
            color: root.ink
            font: root.font
            horizontalAlignment: root.tile ? Text.AlignHCenter : Text.AlignLeft
            verticalAlignment: root.tile ? Text.AlignTop : Text.AlignVCenter
            wrapMode: root.tile ? Text.Wrap : Text.NoWrap
            maximumLineCount: 2
            elide: Text.ElideRight
            Layout.fillWidth: true
            Layout.fillHeight: root.tile
        }
    }

    Keys.onEnterPressed: clicked()
    Keys.onReturnPressed: clicked()
    Accessible.name: Kirigami.MnemonicData.plainTextLabel
}
