// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kinolune.panel

// Night light: what it is, on and off, and its timetable in the settings.
Page {
    id: page

    readonly property var screen: host.backends.screen
    heading: host.say("night")
    settings: "kcm_nightlight"
    settingsName: host.say("nightSettings")
    corner: SwitchBox {
        checked: page.screen.nightSet && !page.screen.nightHeld
        name: page.host.say("night")
        // It has no timetable yet: that is chosen in the settings.
        onActivated: page.screen.nightSet ? page.screen.holdNight() : page.host.settings("kcm_nightlight")
    }

    PanelText {
        Layout.fillWidth: true
        role: "second"
        wrapMode: Text.Wrap
        text: page.host.say("nightText")
    }
    PanelText {
        Layout.fillWidth: true
        Layout.topMargin: 12
        visible: page.screen.nightSet && !page.screen.nightAlways && !page.screen.nightHeld && !isNaN(page.screen.nightNext.getTime())
        text: visible ? page.host.say(page.screen.nightNow ? "nightUntil" : "nightFrom", page.host.time(page.screen.nightNext)) : ""
    }
}
