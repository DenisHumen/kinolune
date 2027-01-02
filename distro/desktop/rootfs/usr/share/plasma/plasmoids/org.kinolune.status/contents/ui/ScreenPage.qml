// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kinolune.panel

// The brightness of every screen and of the keys.
Page {
    id: page

    readonly property var screen: host.backends.screen
    heading: host.say("brightness")
    settings: "kcm_kscreen"
    settingsName: host.say("screenSettings")

    Repeater {
        model: page.screen.brightness.displays
        ColumnLayout {
            id: display
            required property string label
            required property int index
            readonly property var it: page.screen.screens.objectAt(index)
            Layout.fillWidth: true
            Layout.bottomMargin: 16
            spacing: 8
            PanelText { Layout.fillWidth: true; text: display.label }
            Bar {
                Layout.fillWidth: true
                name: display.label
                sign: "brightness"
                value: display.it?.percent ?? 0
                onMoved: value => display.it.set(value)
            }
        }
    }
    PanelText { Layout.fillWidth: true; Layout.bottomMargin: 8; text: page.host.say("keys"); visible: keys.visible }
    Bar {
        id: keys
        readonly property var control: page.screen.keys
        Layout.fillWidth: true
        visible: control.isBrightnessAvailable
        name: page.host.say("keys")
        sign: "keyboard"
        value: control.brightnessMax > 0 ? 100 * control.brightness / control.brightnessMax : 0
        onMoved: value => control.brightness = Math.round(value / 100 * control.brightnessMax)
    }
}
