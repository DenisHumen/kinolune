// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// One notice: who, when, what. A press opens what it is about, a cross or a swipe takes it away.
Press {
    id: notice

    required property var model
    required property int index
    required property var sheet
    readonly property var history: sheet.applet.history
    readonly property bool job: history.isJob(model)
    readonly property bool running: history.runs(model)
    readonly property string title: model.summary || model.applicationName || ""
    readonly property string body: plain(model.body ?? "")
    readonly property var made: isNaN(model.updated?.getTime()) ? model.created : model.updated
    readonly property string moment: when(made)
    property bool unfolded: false

    function plain(text) {
        return text.replace(/<br ?\/?>/g, "\n").replace(/<[^>]*>/g, "")
            .replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, "\"").replace(/&#39;|&apos;/g, "'").replace(/&nbsp;/g, " ").replace(/&amp;/g, "&").trim();
    }
    function when(date) {
        const now = sheet.applet.now, locale = sheet.applet.locale;
        if (date.toDateString() === now.toDateString()) return date.toLocaleTimeString(locale, Locale.ShortFormat);
        const before = new Date(now);
        before.setDate(before.getDate() - 1);
        return date.toDateString() === before.toDateString() ? sheet.say("yesterday") : date.toLocaleDateString(locale, sheet.applet.dayFirst ? "d MMM" : "MMM d");
    }

    implicitHeight: inside.implicitHeight + 24
    well.raised: true
    name: `${model.applicationName}, ${moment}: ${title}`
    description: body
    onActivated: {
        if (model.hasDefaultAction) {
            history.open(index);
            sheet.applet.expanded = false;
        } else {
            unfolded = !unfolded;
        }
    }
    Keys.onDeletePressed: history.remove(index)

    x: 0
    opacity: 1 - Math.min(0.8, Math.abs(swipe.activeTranslation.x) / width)
    transform: Translate { x: swipe.active ? swipe.activeTranslation.x : 0 }
    DragHandler {
        id: swipe
        target: null
        yAxis.enabled: false
        acceptedDevices: PointerDevice.TouchScreen
        property real far: 0
        onActiveTranslationChanged: far = activeTranslation.x || far
        onActiveChanged: if (!active && Math.abs(far) > notice.width / 3 && !notice.running) notice.history.remove(notice.index)
    }

    RowLayout {
        id: inside
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 12
        spacing: 12

        Kirigami.Icon {
            Layout.alignment: Qt.AlignTop
            implicitWidth: 32
            implicitHeight: 32
            source: notice.model.image || notice.model.iconName || notice.model.applicationIconName || "preferences-desktop-notification"
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                PanelText { Layout.fillWidth: true; role: "second"; text: notice.model.applicationName || notice.model.originName || "" }
                Item {
                    Layout.preferredWidth: Math.max(16, clock.implicitWidth)
                    Layout.preferredHeight: 16
                    readonly property bool cross: (notice.containsMouse || notice.activeFocus || remove.containsMouse || remove.activeFocus) && !notice.running
                    PanelText { id: clock; anchors.right: parent.right; role: "second"; text: notice.moment; visible: !parent.cross }
                    Press {
                        id: remove
                        anchors.right: parent.right
                        anchors.rightMargin: -4
                        anchors.verticalCenter: parent.verticalCenter
                        width: 24
                        height: 24
                        radius: 12
                        grow: 8
                        visible: parent.cross
                        name: notice.sheet.say("remove")
                        onActivated: notice.history.remove(notice.index)
                        Glyph { anchors.centerIn: parent; name: "close"; size: 16 }
                    }
                }
            }
            PanelText {
                Layout.fillWidth: true
                text: notice.title
                wrapMode: notice.unfolded ? Text.Wrap : Text.NoWrap
                lineHeight: 20
            }
            PanelText {
                Layout.fillWidth: true
                Layout.topMargin: 2
                role: "second"
                visible: text !== ""
                text: notice.body
                wrapMode: notice.unfolded ? Text.Wrap : Text.NoWrap
                maximumLineCount: notice.unfolded ? 8 : 1
            }
            Rectangle { // a copy that goes on
                Layout.fillWidth: true
                Layout.topMargin: 8
                Layout.preferredHeight: 4
                visible: notice.running
                radius: 2
                color: Qt.alpha(Kirigami.Theme.textColor, 0.24)
                Rectangle { width: parent.width * (notice.model.percentage ?? 0) / 100; height: 4; radius: 2; color: Kirigami.Theme.textColor }
            }
            Flow {
                Layout.fillWidth: true
                Layout.topMargin: 8
                spacing: 8
                visible: answers.count > 0 || stop.visible
                Repeater {
                    id: answers
                    model: notice.job ? 0 : notice.model.actionNames ?? 0
                    PushButton {
                        required property int index
                        required property string modelData
                        implicitHeight: 32
                        radius: 8
                        grow: 4
                        text: notice.model.actionLabels[index] ?? modelData
                        onActivated: notice.history.act(notice.index, modelData)
                    }
                }
                PushButton {
                    id: stop
                    implicitHeight: 32
                    radius: 8
                    visible: notice.running && Boolean(notice.model.killable)
                    text: notice.sheet.say("stop")
                    onActivated: notice.history.stop(notice.index)
                }
            }
        }
    }
}
