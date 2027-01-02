// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.networkmanager as NMQt
import org.kde.plasma.networkmanagement as PlasmaNM
import org.kde.plasma.workspace.dbus as DBus

// The network, of plasma-nm. The list of networks is made only for an open popup (networks()).
QtObject {
    id: network

    readonly property string icon: sign.connectionIcon
    readonly property bool connecting: sign.connecting
    readonly property bool wired: /wired-activated/.test(icon)
    readonly property bool wifi: /(wireless|mobile)-\d/.test(icon)
    readonly property int strength: Number(icon.match(/\d+/)?.[0] ?? 100)
    readonly property string ssid: wireless.wifiSSID
    readonly property bool signIn: status.connectivity === NMQt.NetworkManager.Portal // a page asks first
    readonly property bool limited: status.connectivity === NMQt.NetworkManager.Limited

    readonly property bool hasWifi: devices.wirelessDeviceAvailable && enabled.wirelessHwEnabled
    readonly property bool wifiOn: enabled.wirelessEnabled
    readonly property bool on: enabled.networkingEnabled
    readonly property bool flight: PlasmaNM.Configuration.airplaneModeEnabled

    readonly property PlasmaNM.NetworkStatus status: PlasmaNM.NetworkStatus {}
    readonly property PlasmaNM.ConnectionIcon sign: PlasmaNM.ConnectionIcon { connectivity: network.status.connectivity }
    readonly property PlasmaNM.WirelessStatus wireless: PlasmaNM.WirelessStatus {}
    readonly property PlasmaNM.EnabledConnections enabled: PlasmaNM.EnabledConnections {}
    readonly property PlasmaNM.AvailableDevices devices: PlasmaNM.AvailableDevices {}
    readonly property PlasmaNM.Handler handler: PlasmaNM.Handler {
        onConnectionActivationFailed: (path, reason) => network.failed(reason)
    }
    signal failed(string reason)

    // The switch of the tile: Wi-Fi where there is one, the whole network where there is only a cable.
    function toggle() {
        if (flight) {
            handler.enableAirplaneMode(false);
            PlasmaNM.Configuration.airplaneModeEnabled = false;
        } else if (hasWifi) {
            handler.enableWireless(!wifiOn);
        } else {
            handler.enableNetworking(!on);
        }
    }
    function openSignIn() { Qt.openUrlExternally(status.networkCheckUrl); }

    readonly property Component networks: PlasmaNM.AppletProxyModel {
        sourceModel: PlasmaNM.NetworkModel {}
    }
    readonly property Component cable: DBus.Properties {
        busType: DBus.BusType.System
        service: "org.freedesktop.NetworkManager"
        iface: "org.freedesktop.NetworkManager.Device.Wired"
        readonly property int speed: Number(properties.Speed?.value ?? properties.Speed ?? 0) // Mbit/s
    }

    function active(item) { return item.ConnectionState === PlasmaNM.Enums.Activated; }
    function busy(item) { return item.ConnectionState === PlasmaNM.Enums.Activating || item.ConnectionState === PlasmaNM.Enums.Deactivating; }
    function isWired(item) { return item.Type === PlasmaNM.Enums.Wired; }
    function isWifi(item) { return item.Type === PlasmaNM.Enums.Wireless; }
    function isVpn(item) { return item.Type === PlasmaNM.Enums.Vpn; }
    function open(item) { return item.SecurityType <= PlasmaNM.Enums.NoneSecurity || item.SecurityType === PlasmaNM.Enums.OWE; }
    function wep(item) { return item.SecurityType === PlasmaNM.Enums.StaticWep; }
    // A new network with one password for all: we ask for it here. Every other kind (a name and a
    // password of an office, a certificate) is asked by the window of Plasma.
    function asksHere(item) {
        return !item.Uuid && isWifi(item) && [PlasmaNM.Enums.StaticWep, PlasmaNM.Enums.WpaPsk, PlasmaNM.Enums.Wpa2Psk, PlasmaNM.Enums.SAE].includes(item.SecurityType);
    }
    function connectTo(item, password) {
        if (item.Uuid) {
            handler.activateConnection(item.ConnectionPath, item.DevicePath, item.SpecificPath);
        } else if (password) {
            handler.addAndActivateConnection(item.DevicePath, item.SpecificPath, password);
        } else {
            handler.addAndActivateConnection(item.DevicePath, item.SpecificPath);
        }
    }
    function disconnect(item) { handler.deactivateConnection(item.ConnectionPath, item.DevicePath); }
    // While a password is typed the rows must not change places.
    function hold(model, row, still) { model.setData(model.index(row, 0), still, PlasmaNM.NetworkModel.DelayModelUpdatesRole); }
    function scan() { if (hasWifi && wifiOn && !flight) handler.requestScan(); }
}
