// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kinolune.panel

// The parts of Plasma behind the state. Each is null when its module is not there or has changed.
Item {
    id: all

    property bool silent: false // the popup is open and shows the change itself
    readonly property var sound: sound.item
    readonly property var network: network.item
    readonly property var bluetooth: bluetooth.item
    readonly property var screen: screen.item
    readonly property var power: power.item
    readonly property var notices: notices.item
    readonly property var layouts: layouts.item
    readonly property var camera: camera.item
    readonly property var session: session.item
    readonly property var tray: tray.item
    readonly property var server: server.item

    visible: false
    Loader { id: sound; source: "BackendSound.qml" }
    Loader { id: network; source: "BackendNetwork.qml" }
    Loader { id: bluetooth; source: "BackendBluetooth.qml" }
    Loader { id: screen; source: "BackendScreen.qml" }
    Loader { id: power; source: "BackendPower.qml" }
    Loader { id: notices; source: Look.file("BackendQuiet.qml") }
    Loader { id: layouts; source: "BackendLayouts.qml" }
    Loader { id: camera; source: "BackendCamera.qml" }
    Loader { id: session; source: "BackendSession.qml" }
    Loader { id: tray; source: "BackendTray.qml" }
    Loader { id: server; source: "BackendServer.qml" }
    Binding { target: screen.item; property: "silent"; value: all.silent; when: screen.item !== null }
    Binding { target: power.item; property: "silent"; value: all.silent; when: power.item !== null }
}
