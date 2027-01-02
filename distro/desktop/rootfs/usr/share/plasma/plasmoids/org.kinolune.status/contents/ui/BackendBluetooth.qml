// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.bluezqt as BluezQt
import org.kde.plasma.private.bluetooth as PlasmaBt

// Bluetooth, of bluedevil. Pairing is its own window, with the codes that devices show.
QtObject {
    readonly property bool present: BluezQt.Manager.adapters.length > 0 || BluezQt.Manager.bluetoothBlocked
    readonly property bool on: BluezQt.Manager.bluetoothOperational
    readonly property var connected: BluezQt.Manager.connectedDevices.map(device => device.name)
    readonly property PlasmaBt.DevicesProxyModel devices: PlasmaBt.DevicesProxyModel {
        hideBlockedDevices: true
        Component.onCompleted: sourceModel = PlasmaBt.SharedDevicesStateProxyModel
    }

    function toggle() {
        const wanted = !on;
        BluezQt.Manager.bluetoothBlocked = !wanted;
        BluezQt.Manager.adapters.forEach(adapter => adapter.powered = wanted);
    }
    function pair() { PlasmaBt.LaunchApp.launchWizard(); }
    function press(item) {
        if (item.Connecting || item.Disconnecting) {
            return;
        }
        if (item.Connected) {
            PlasmaBt.SharedDevicesStateProxyModel.registerDisconnectingCallForDeviceUbi(item.Device.disconnectFromDevice(), item.Ubi);
        } else {
            PlasmaBt.SharedDevicesStateProxyModel.registerConnectingCallForDeviceUbi(item.Device.connectToDevice(), item.Ubi);
        }
    }
    function sign(item) {
        switch (item.Type) {
        case BluezQt.Device.Headset:
        case BluezQt.Device.Headphones:
        case BluezQt.Device.OtherAudio: return "volume";
        case BluezQt.Device.Keyboard: return "keyboard";
        case BluezQt.Device.Joypad: return "gamepad";
        case BluezQt.Device.Phone: return "phone";
        case BluezQt.Device.Camera: return "camera";
        case BluezQt.Device.Printer: return "printer";
        case BluezQt.Device.Tablet: return "tablet";
        }
        return "bluetooth";
    }
}
