// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kinolune.panel

// Devices that the computer knows, and the way to a new one.
Page {
    id: page

    readonly property var blue: host.backends.bluetooth
    heading: host.say("bluetooth")
    settings: "kcm_bluetooth"
    settingsName: host.say("bluetoothSettings")
    corner: SwitchBox {
        checked: page.blue.on
        name: page.host.say("bluetooth")
        onActivated: page.blue.toggle()
    }

    Repeater {
        id: list
        model: page.blue.on ? page.blue.devices : null
        ListRow {
            required property var model
            Layout.fillWidth: true
            implicitHeight: 48
            sign: page.blue.sign(model)
            title: model.DeviceFullName || model.Name || ""
            chosen: model.Connected
            line: [
                model.Connecting || model.Disconnecting ? page.host.say("connecting") : model.ConnectionFailed ? page.host.say("didNotConnect")
                    : page.host.say(model.Connected ? "connected" : "notInUse"),
                model.Battery ? page.host.say("charge", model.Battery.percentage) : ""
            ].filter(t => t !== "").join(", ")
            onActivated: page.blue.press(model)
        }
    }
    PanelText {
        Layout.fillWidth: true
        Layout.margins: 8
        visible: list.count === 0
        role: "second"
        text: page.host.say(page.blue.on ? "noDevices" : "off")
    }
    ListRow {
        Layout.fillWidth: true
        implicitHeight: 48
        visible: page.blue.on
        sign: "add"
        title: page.host.say("addDevice")
        onActivated: { page.blue.pair(); page.host.close(); }
    }
}
