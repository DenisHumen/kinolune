// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kinolune.panel

// Battery and the power profile.
Page {
    id: page

    readonly property var power: host.backends.power
    heading: host.say("powerTitle")
    settings: "kcm_powerdevilprofilesconfig"
    settingsName: host.say("powerSettings")

    function left() {
        const minutes = Math.round(power.left / 60000);
        if (power.charging || minutes < 1) return "";
        return host.say("left", minutes < 60 ? host.say("minutes", minutes) : host.say("hours", Math.floor(minutes / 60), minutes % 60));
    }

    RowLayout {
        Layout.fillWidth: true
        Layout.bottomMargin: 12
        Layout.leftMargin: 8
        visible: page.power.battery
        spacing: 12
        BatterySign { percent: page.power.percent; charging: page.power.charging }
        ColumnLayout {
            spacing: 0
            PanelText { Layout.fillWidth: true; text: page.host.say(page.power.charging ? "charging" : "battery", page.power.percent) }
            PanelText { Layout.fillWidth: true; role: "second"; text: page.left(); visible: text !== "" }
        }
    }
    Repeater {
        model: page.power.profiles
        ListRow {
            required property string modelData
            readonly property string word: page.host.say(modelData)
            Layout.fillWidth: true
            title: word.charAt(0).toUpperCase() + word.slice(1)
            line: page.host.say("about " + modelData)
            chosen: page.power.profile === modelData
            checkable: true
            checked: chosen
            onActivated: page.power.choose(modelData)
        }
    }
}
