// SPDX-License-Identifier: MPL-2.0
//
// Clock and notices (DSN-078): docs/design/os-v3/panel/README.md, section 9. Large time, a small
// date, the number of unread notices; behind them the notices and the month.
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

import org.kinolune.panel

import "words.js" as Words

PlasmoidItem {
    id: root

    readonly property var clock: time.item
    readonly property var history: notices.item
    readonly property var quiet: quietness.item
    Loader { id: time; visible: false; source: "BackendTime.qml" }
    Loader { id: notices; visible: false; source: "BackendHistory.qml" }
    Loader { id: quietness; visible: false; source: Look.file("BackendQuiet.qml") }

    readonly property var now: clock?.dateTime ?? new Date()
    readonly property int unread: history?.unread ?? 0
    readonly property bool still: quiet?.quiet ?? false

    readonly property var locale: Qt.locale()
    // "20:47", or "8:47" and "PM" where a day has two halves.
    readonly property string face: now.toLocaleTimeString(locale, locale.timeFormat(Locale.ShortFormat))
    readonly property string hours: face.match(/\d+\D\d+/)?.[0] ?? face
    readonly property string half: face.replace(hours, "").trim()
    readonly property string day: now.toLocaleDateString(locale, "dddd")
    readonly property string date: now.toLocaleDateString(locale, dayFirst ? "d MMMM" : "MMMM d")
    readonly property bool dayFirst: !/M.*d/.test(locale.dateFormat(Locale.ShortFormat))

    function say(key, ...values) { return Speech.say(Words.words, locale.name, key, ...values); }
    function settings(page) { exits.item?.settings(page); }
    Loader { id: exits; visible: false; source: "BackendSettings.qml" }

    // Room for the longest day and date of the language, so the panel does not move at midnight.
    readonly property int dateWidth: {
        let wide = 0;
        for (let i = 0; i < 12; i++) {
            const day = new Date(2027, i, 28);
            wide = Math.max(wide, small.advanceWidth(day.toLocaleDateString(locale, dayFirst ? "d MMMM" : "MMMM d")));
            wide = i < 7 ? Math.max(wide, small.advanceWidth(new Date(2027, 1, 1 + i).toLocaleDateString(locale, "dddd"))) : wide;
        }
        return Math.ceil(wide);
    }
    // The room that today does not need stays at the left, so the badge stands by the date.
    readonly property int dayWidth: Math.min(dateWidth, Math.ceil(Math.max(small.advanceWidth(day), small.advanceWidth(date))))
    FontMetrics { id: small; font: sample.font }
    PanelText { id: sample; role: "second"; visible: false }
    PanelText { id: large; role: "clock"; visible: false; text: root.hours.replace(/\d/g, "0") }
    PanelText { id: letters; visible: false; text: root.half }

    readonly property int markWidth: still ? 18 + 12 : unread > 0 ? Math.max(20, Math.ceil(badge.implicitWidth)) + 12 : 0
    Badge { id: badge; visible: false; size: 20; count: root.unread }
    readonly property int timeWidth: Math.ceil(large.implicitWidth) + (half !== "" ? Math.ceil(letters.implicitWidth) + 5 : 0)
    readonly property Block block: Block {
        // With the date, and the time alone.
        sizes: [28 + root.markWidth + root.dateWidth + 12 + root.timeWidth, 28 + root.markWidth + root.timeWidth]
    }

    preferredRepresentation: compactRepresentation
    Plasmoid.constraintHints: Plasmoid.CanFillArea
    Plasmoid.status: expanded ? PlasmaCore.Types.RequiresAttentionStatus : PlasmaCore.Types.ActiveStatus
    hideOnWindowDeactivate: true
    onExpandedChanged: open => { if (!open) history?.read(); }

    toolTipMainText: now.toLocaleDateString(locale, Locale.LongFormat)
    toolTipSubText: [still ? say("quiet") : "", unread > 0 ? say("unread", unread) : say("empty")].filter(t => t !== "").join("\n")
    toolTipTextFormat: Text.PlainText

    compactRepresentation: Cell {
        id: cell

        name: `${root.hours}${root.half ? " " + root.half : ""}, ${root.day}, ${root.date}`
        description: [root.still ? root.say("quiet") : "", root.unread > 0 ? root.say("unread", root.unread) : ""].filter(t => t !== "").join(", ")
        radius: root.block.cellRadius
        well.open: root.expanded
        Layout.minimumWidth: vertical ? 0 : root.block.sizes[root.block.level]
        Layout.preferredWidth: vertical ? -1 : Layout.minimumWidth
        Layout.maximumWidth: vertical ? Infinity : Layout.minimumWidth
        onActivated: root.expanded = !root.expanded

        Row {
            height: parent.height
            leftPadding: root.block.level === 0 && !cell.vertical ? root.dateWidth - root.dayWidth : 0
            spacing: 12

            Badge {
                anchors.verticalCenter: parent.verticalCenter
                size: 20
                count: root.unread
                visible: root.unread > 0 && !root.still
            }
            Glyph {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.still
                name: "dnd"
                size: 18
            }
            Column {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.block.level === 0 && !cell.vertical
                width: root.dayWidth
                component Small: PanelText {
                    anchors.right: parent.right
                    role: "second"
                    color: root.expanded || cell.containsPress ? Kirigami.Theme.textColor : Look.second(Kirigami.Theme.textColor)
                }
                Small { text: root.day }
                Small { text: root.date }
            }
            Row {
                anchors.verticalCenter: parent.verticalCenter
                width: root.timeWidth
                spacing: 5
                PanelText { role: "clock"; text: root.hours }
                // On one line with the feet of the digits.
                PanelText { anchors.verticalCenter: parent.verticalCenter; anchors.verticalCenterOffset: 5; text: root.half; visible: text !== "" }
            }
        }
    }

    fullRepresentation: ClockPopup { applet: root }

    PlasmaCore.Action {
        id: configure
        text: root.say("dateSettings")
        icon.name: "configure"
        onTriggered: root.settings("kcm_clock")
    }
    PlasmaCore.Action {
        id: noticesPage
        text: root.say("noticeSettings")
        icon.name: "preferences-desktop-notification"
        onTriggered: root.settings("kcm_notifications")
    }
    Plasmoid.contextualActions: [noticesPage]
    Component.onCompleted: Plasmoid.setInternalAction("configure", configure)
}
