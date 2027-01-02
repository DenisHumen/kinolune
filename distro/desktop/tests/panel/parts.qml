// SPDX-License-Identifier: MPL-2.0
// The shared parts of the panel in all their states on one sheet, for the eyes:
//   panel-shots.sh "run qml-qt6 /tree/distro/desktop/tests/panel/parts.qml" "sleep 3" "shot parts"
import QtQuick
import QtQuick.Layouts
import QtQuick.Window

import org.kde.kirigami as Kirigami
import org.kinolune.panel
import "file:///usr/lib64/qt6/qml/org/kinolune/panel/glyphs.js" as Glyphs

Window {
    visible: true
    width: 1240
    height: 860
    title: "Parts"
    color: Kirigami.Theme.backgroundColor

    ColumnLayout {
        anchors { left: parent.left; right: parent.right; top: parent.top; margins: 24 }
        spacing: 20

        RowLayout {
            spacing: 16
            Repeater {
                model: [{}, { hovered: true }, { raised: true }, { raised: true, hovered: true }, { inUse: true }, { inUse: true, hovered: true },
                        { pressed: true }, { focused: true }, { raised: true, filled: true }]
                Well {
                    required property var modelData
                    Layout.preferredWidth: 96
                    Layout.preferredHeight: 48
                    Component.onCompleted: Object.assign(this, modelData)
                    PanelText { anchors.centerIn: parent; text: Object.keys(parent.modelData).join("+") || "rest"; role: "second" }
                }
            }
        }
        RowLayout {
            spacing: 24
            Repeater {
                model: [[1, -1], [2, -1], [3, -1], [1, 0], [3, 1], [5, 4]]
                Marks { required property var modelData; count: modelData[0]; active: modelData[1] }
            }
            Marks { progress: 0.62 }
            Marks { progress: 0.01 }
            Repeater {
                model: [0, 0.03, 0.46, 1]
                Ring { required property real modelData; progress: modelData; sign: modelData === 0.46 ? "pause" : "play" }
            }
            Ring { size: 52; signSize: 24; progress: 0.7 }
            Badge { count: 3 }
            Badge { count: 27 }
            Badge { count: 120 }
            Badge { call: true }
            Badge { count: 2; size: 20 }
        }
        RowLayout {
            spacing: 24
            Repeater {
                model: ["title", "second", "heading", "body", "clock", "badge"]
                PanelText { required property string modelData; role: modelData; text: modelData === "clock" ? "20:47" : "Осталось 8 мин, їжак" }
            }
        }
        RowLayout {
            spacing: 20
            Repeater {
                model: [16, 20, 24]
                Row {
                    required property int modelData
                    spacing: 10
                    Repeater {
                        model: ["launcher", "volume", "wired", "wifi", "television"]
                        Glyph { required property string modelData; name: modelData; size: parent.modelData }
                    }
                }
            }
        }
        Flow {
            Layout.fillWidth: true
            spacing: 10
            Repeater {
                model: Object.keys(Glyphs.signs)
                Column {
                    id: one
                    required property string modelData
                    width: 76
                    spacing: 4
                    Glyph { anchors.horizontalCenter: parent.horizontalCenter; name: one.modelData; size: 24 }
                    PanelText { width: parent.width; horizontalAlignment: Text.AlignHCenter; text: one.modelData; role: "second"; font.pixelSize: 10; lineHeight: 12 }
                }
            }
        }
    }
}
