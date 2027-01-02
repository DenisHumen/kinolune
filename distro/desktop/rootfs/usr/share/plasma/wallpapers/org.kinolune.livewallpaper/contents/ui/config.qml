// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as QQC2
import org.kde.kirigami as Kirigami

Kirigami.FormLayout {
    id: root
    twinFormLayouts: parentLayout ? [parentLayout] : []

    property var parentLayout
    property alias formLayout: root
    property var configDialog
    property var wallpaperConfiguration

    property string cfg_Film
    property string cfg_FilmDefault
    property bool cfg_Moving
    property bool cfg_MovingDefault
    property int cfg_Speed
    property int cfg_SpeedDefault
    property bool cfg_WithoutCard
    property bool cfg_WithoutCardDefault

    readonly property string chosen: Films.id(cfg_Film)
    // Only what lasts: a covered desktop is no news for somebody in this window.
    readonly property string rest: !chosen ? "nofilm" : !cfg_Moving ? "" : Machine.noCard && !cfg_WithoutCard ? "nocard" : Machine.rest === "locked" ? "" : Machine.rest

    RowLayout {
        Kirigami.FormData.label: Texts.get("colour")
        visible: Films.ids.length > 0
        spacing: Kirigami.Units.largeSpacing

        Repeater {
            model: Films.ids
            delegate: QQC2.AbstractButton {
                id: colour
                required property string modelData
                checkable: true
                autoExclusive: true
                checked: modelData === root.chosen
                text: Films.title(modelData)
                onClicked: root.cfg_Film = modelData.replace(/^\d+-/, "")
                Accessible.role: Accessible.RadioButton

                contentItem: ColumnLayout {
                    spacing: Kirigami.Units.smallSpacing
                    Kirigami.ShadowedImage {
                        Layout.preferredWidth: Kirigami.Units.gridUnit * 9
                        Layout.preferredHeight: Math.round(width * 9 / 16)
                        source: Films.still(colour.modelData)
                        sourceSize.width: 480
                        fillMode: Image.PreserveAspectCrop
                        radius: Kirigami.Units.cornerRadius
                        border.width: colour.checked || colour.visualFocus ? 2 : 1
                        border.color: colour.checked || colour.visualFocus ? Kirigami.Theme.highlightColor : Kirigami.ColorUtils.linearInterpolation(Kirigami.Theme.backgroundColor, Kirigami.Theme.textColor, 0.2)
                    }
                    QQC2.Label {
                        Layout.alignment: Qt.AlignHCenter
                        text: colour.text
                        font.bold: colour.checked
                    }
                }
            }
        }
    }

    QQC2.Switch {
        Kirigami.FormData.label: Texts.get("movement")
        visible: Films.ids.length > 0
        text: Texts.get("moving")
        checked: root.cfg_Moving
        onToggled: root.cfg_Moving = checked
    }

    QQC2.ComboBox {
        Kirigami.FormData.label: Texts.get("speed")
        visible: Films.ids.length > 0
        enabled: root.cfg_Moving
        textRole: "text"
        valueRole: "value"
        model: [
            {
                text: Texts.get("slow"),
                value: 50
            },
            {
                text: Texts.get("normal"),
                value: 100
            },
            {
                text: Texts.get("fast"),
                value: 150
            }
        ]
        // A value of a theme may lie between ours: the nearest is shown, nothing is changed.
        currentIndex: root.cfg_Speed < 75 ? 0 : root.cfg_Speed < 125 ? 1 : 2
        onActivated: root.cfg_Speed = currentValue
    }

    QQC2.Label {
        Layout.fillWidth: true
        Layout.maximumWidth: Kirigami.Units.gridUnit * 26
        text: Texts.get(root.rest || "rests")
        wrapMode: Text.WordWrap
        opacity: 0.75
    }
}
