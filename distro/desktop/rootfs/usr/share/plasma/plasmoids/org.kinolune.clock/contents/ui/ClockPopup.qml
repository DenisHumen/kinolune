// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid

import org.kinolune.panel

// Notices at the left, the month at the right; one under the other where the screen is narrow.
PopupFrame {
    id: popup

    required property var applet
    readonly property var area: Plasmoid.containment?.availableScreenRect ?? Qt.rect(0, 0, 1920, 1000)
    readonly property bool narrow: area.width < 760 + 16
    // Four notices, and no higher than the screen leaves.
    readonly property real most: Math.max(200, area.height - 16 - 40)

    padding: 20
    contentWidth: narrow ? Math.min(400, area.width - 56) : 692
    focus: true

    function say(key, ...values) { return applet.say(key, ...values); }

    GridLayout {
        Layout.fillWidth: true
        columns: popup.narrow ? 1 : 2
        columnSpacing: 40
        rowSpacing: 20

        ColumnLayout {
            Layout.preferredWidth: popup.narrow ? popup.contentWidth : 400
            Layout.maximumWidth: Layout.preferredWidth
            Layout.alignment: Qt.AlignTop
            Layout.fillHeight: true
            spacing: 0
            visible: popup.applet.history !== null

            RowLayout {
                Layout.fillWidth: true
                Layout.preferredHeight: 28
                Layout.bottomMargin: 12
                PanelText {
                    Layout.fillWidth: true
                    role: "heading"
                    text: popup.say("notices")
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }
                Press {
                    Layout.preferredWidth: Math.ceil(clear.implicitWidth) + 16
                    Layout.preferredHeight: 28
                    Layout.rightMargin: -8
                    radius: 8
                    grow: 8
                    visible: (popup.applet.history?.old ?? 0) > 0
                    name: clear.text
                    onActivated: popup.applet.history.clear()
                    PanelText { id: clear; anchors.centerIn: parent; role: "second"; text: popup.say("clear") }
                }
            }
            ListView {
                id: list
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredHeight: count === 0 ? 96 : Math.min(contentHeight, 4 * 86 + 3 * 8, popup.most - 28 - 12 - 56 - (popup.narrow ? month.implicitHeight + 20 : 0))
                Layout.minimumHeight: Layout.preferredHeight
                model: popup.applet.history?.model ?? null
                spacing: 8
                clip: contentHeight > height
                boundsBehavior: Flickable.StopAtBounds
                // All of them, so the height is right from the start; a history is not long.
                cacheBuffer: 4000
                delegate: Notice {
                    width: list.width
                    sheet: popup
                }
                remove: Transition { NumberAnimation { property: "opacity"; to: 0; duration: Kirigami.Units.shortDuration } }
                displaced: Transition { NumberAnimation { property: "y"; duration: Kirigami.Units.shortDuration } }

                ColumnLayout {
                    anchors.centerIn: parent
                    visible: list.count === 0
                    spacing: 8
                    Glyph { Layout.alignment: Qt.AlignHCenter; name: "notification"; size: 24; color: Look.second(Kirigami.Theme.textColor) }
                    PanelText { role: "second"; text: popup.say("empty"); Accessible.role: Accessible.StaticText; Accessible.name: text }
                }
                Rectangle {
                    parent: list
                    visible: list.contentHeight > list.height
                    x: list.width + 4
                    y: list.visibleArea.yPosition * list.height
                    width: 3
                    height: list.visibleArea.heightRatio * list.height
                    radius: 1.5
                    color: Qt.alpha(Kirigami.Theme.textColor, 0.32)
                }
            }
            Press {
                id: quiet
                readonly property var it: popup.applet.quiet
                Layout.fillWidth: true
                Layout.preferredHeight: 36
                Layout.topMargin: 20
                visible: it !== null
                radius: 18
                grow: 4
                checkable: true
                checked: it?.quiet ?? false
                name: popup.say("quiet")
                description: state.text
                onActivated: it.toggle()
                Rectangle {
                    width: 36
                    height: 36
                    radius: 18
                    color: quiet.checked ? Kirigami.Theme.textColor : Qt.alpha(Kirigami.Theme.textColor, 0.12)
                    Glyph { anchors.centerIn: parent; name: "dnd"; size: 20; color: quiet.checked ? Kirigami.Theme.backgroundColor : Kirigami.Theme.textColor }
                }
                Column {
                    x: 46
                    width: parent.width - 58
                    anchors.verticalCenter: parent.verticalCenter
                    PanelText { width: parent.width; text: popup.say("quiet") }
                    PanelText {
                        id: state
                        width: parent.width
                        role: "second"
                        text: {
                            const q = quiet.it;
                            if (!q) return "";
                            if (q.quiet) return q.asked && !q.open ? popup.say("until", q.until.toLocaleTimeString(popup.applet.locale, Locale.ShortFormat)) : popup.say("on");
                            return popup.say(q.duringFilms ? "quietFilm" : "off");
                        }
                    }
                }
            }
        }
        Month {
            id: month
            Layout.alignment: Qt.AlignTop | Qt.AlignHCenter
            applet: popup.applet
        }
    }
    Connections {
        target: popup.applet
        function onExpandedChanged() { month.home(); list.positionViewAtBeginning(); }
    }
}
