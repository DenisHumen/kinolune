// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami

import org.kinolune.panel

import "month.js" as Calendar

// A month, cells of 36. The wheel, Page Up and Page Down turn it, Home comes back to today.
ColumnLayout {
    id: month

    required property var applet
    property int year: applet.now.getFullYear()
    property int page: applet.now.getMonth()
    readonly property int first: applet.locale.firstDayOfWeek % 7
    readonly property var names: applet.locale
    readonly property string heading: {
        const name = names.standaloneMonthName(page);
        return `${name.charAt(0).toUpperCase()}${name.slice(1)} ${year}`;
    }

    function turn(by) {
        const date = new Date(year, page + by, 1);
        year = date.getFullYear();
        page = date.getMonth();
    }
    function home() {
        year = applet.now.getFullYear();
        page = applet.now.getMonth();
    }

    spacing: 12
    activeFocusOnTab: true
    Keys.onPressed: event => {
        const by = ({ [Qt.Key_PageUp]: -1, [Qt.Key_PageDown]: 1, [Qt.Key_Left]: -1, [Qt.Key_Right]: 1 })[event.key];
        event.accepted = by !== undefined || event.key === Qt.Key_Home;
        if (by !== undefined) turn(by);
        else if (event.key === Qt.Key_Home) home();
    }
    Accessible.role: Accessible.Table
    Accessible.name: `${heading}. ${applet.say("today")}: ${applet.now.toLocaleDateString(applet.locale, Locale.LongFormat)}`
    Accessible.focusable: true

    RowLayout {
        Layout.preferredWidth: 252
        Layout.preferredHeight: 28
        spacing: 2
        PanelText { Layout.fillWidth: true; role: "heading"; text: month.heading; font.underline: month.activeFocus }
        component Turn: Press {
            id: turner
            property string sign
            Layout.preferredWidth: 32
            Layout.preferredHeight: 28
            radius: 10
            grow: 6
            Glyph { anchors.centerIn: parent; name: turner.sign; size: 18 }
        }
        Turn { sign: "chevron-left"; name: month.applet.say("back"); onActivated: month.turn(-1) }
        Turn { sign: "chevron-right"; name: month.applet.say("forward"); Layout.rightMargin: -7; onActivated: month.turn(1) }
    }
    Grid {
        columns: 7
        Repeater {
            model: 7
            PanelText {
                required property int index
                width: 36
                height: 28
                role: "second"
                horizontalAlignment: Text.AlignHCenter
                text: {
                    const name = month.names.standaloneDayName((month.first + index) % 7, Locale.ShortFormat);
                    return name.charAt(0).toUpperCase() + name.slice(1);
                }
            }
        }
        Repeater {
            model: Calendar.days(month.year, month.page, month.first, month.applet.now)
            Rectangle {
                id: day
                required property var modelData
                width: 36
                height: 36
                radius: 18
                color: modelData.today ? Kirigami.Theme.textColor : "transparent"
                PanelText {
                    anchors.fill: parent
                    horizontalAlignment: Text.AlignHCenter
                    role: "body"
                    font.weight: day.modelData.today ? Font.DemiBold : Font.Normal
                    color: day.modelData.today ? Kirigami.Theme.backgroundColor : Kirigami.Theme.textColor
                    opacity: day.modelData.today || day.modelData.inside ? 1 : 0.60
                    text: day.modelData.day
                }
            }
        }
    }
    WheelHandler { onWheel: event => month.turn(event.angleDelta.y > 0 ? -1 : 1) }
}
