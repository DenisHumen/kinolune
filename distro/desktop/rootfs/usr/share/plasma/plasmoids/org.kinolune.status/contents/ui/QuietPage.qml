// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kinolune.panel

// For how long notices stay quiet.
Page {
    id: page

    readonly property var notices: host.backends.notices
    heading: host.say("quiet")
    settings: "kcm_notifications"
    settingsName: host.say("quietSettings")
    corner: SwitchBox {
        checked: page.notices.quiet
        name: page.host.say("quiet")
        onActivated: page.notices.toggle()
    }

    function morning() {
        const date = new Date();
        date.setDate(date.getDate() + (date.getHours() >= 5 ? 1 : 0));
        date.setHours(8, 0, 0, 0);
        return date;
    }

    ListRow {
        Layout.fillWidth: true
        sign: "clock"
        title: page.host.say("quietHour")
        onActivated: page.notices.quietUntil(new Date(Date.now() + 3600000))
    }
    ListRow {
        Layout.fillWidth: true
        sign: "theme-light"
        title: page.host.say("quietMorning")
        news: page.host.time(page.morning())
        onActivated: page.notices.quietUntil(page.morning())
    }
    ListRow {
        Layout.fillWidth: true
        sign: "dnd"
        title: page.host.say("quietOpen")
        chosen: page.notices.open
        onActivated: if (!page.notices.open) { const d = new Date(); d.setFullYear(d.getFullYear() + 1); page.notices.quietUntil(d); }
    }
    PanelText {
        Layout.fillWidth: true
        Layout.topMargin: 12
        Layout.leftMargin: 8
        role: "second"
        wrapMode: Text.Wrap
        text: page.notices.asked && !page.notices.open ? page.host.say("nowOn") + ": " + page.host.say("nightUntil", page.host.time(page.notices.until)).toLowerCase()
            : page.notices.duringFilms ? page.host.say("quietFilm") : ""
    }
}
