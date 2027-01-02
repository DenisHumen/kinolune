// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// Where the sound goes, which microphone listens, and how loud every program is.
Page {
    id: page

    readonly property var sound: host.backends.sound
    heading: host.say("sound")
    settings: "kcm_pulseaudio"
    settingsName: host.say("soundSettings")

    component Title: PanelText {
        Layout.topMargin: 12
        Layout.leftMargin: 4
        Layout.bottomMargin: 4
        role: "second"
        font.weight: Font.DemiBold
        Accessible.role: Accessible.Heading
        Accessible.name: text
    }

    component Devices: Repeater {
        id: devices
        property string sign
        ListRow {
            required property var model
            readonly property var device: model.PulseObject
            Layout.fillWidth: true
            sign: devices.sign
            title: page.sound.title(device, devices.count)
            chosen: device?.default ?? false
            checkable: true
            checked: chosen
            onActivated: device.default = true
        }
    }

    Title { text: page.host.say("outputs"); Layout.topMargin: 0 }
    Devices { model: page.sound.outputs; sign: "volume" }
    Title { text: page.host.say("inputs"); visible: inputs.count > 0 }
    Devices { id: inputs; model: page.sound.inputs; sign: "microphone" }
    Title { text: page.host.say("programs"); visible: programs.count > 0 }
    Repeater {
        id: programs
        model: page.sound.programs
        ColumnLayout {
            id: program
            required property var model
            readonly property var stream: model.PulseObject
            Layout.fillWidth: true
            Layout.bottomMargin: 8
            spacing: 4
            RowLayout {
                Layout.leftMargin: 4
                spacing: 8
                Kirigami.Icon {
                    implicitWidth: 20
                    implicitHeight: 20
                    source: program.model.IconName || "application-x-executable"
                }
                PanelText { Layout.fillWidth: true; font.weight: Font.Medium; text: program.stream?.client?.name ?? program.model.Name ?? "" }
            }
            Bar {
                Layout.fillWidth: true
                name: program.stream?.client?.name ?? ""
                sign: program.stream?.muted ? "volume-mute" : "volume"
                signName: page.host.say(program.stream?.muted ? "unmute" : "mute")
                value: program.stream ? page.sound.part(program.stream) : 0
                dimmed: program.stream?.muted ?? false
                maximumValue: Math.max(100, value)
                onMoved: value => page.sound.put(program.stream, value)
                onSignPressed: program.stream.muted = !program.stream.muted
            }
        }
    }
}
