// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kde.plasma.extras as PlasmaExtras

import org.kinolune.panel

// Networks. A password that is one for everybody is asked in the row; names, certificates and a
// refused password are asked by the window of Plasma (its keeper of passwords works as always).
Page {
    id: page

    readonly property var net: host.backends.network
    property string asking: "" // the network whose password is typed now
    property string tried: ""

    heading: host.say("network")
    settings: "kcm_networkmanagement"
    settingsName: host.say("networkSettings")
    corner: SwitchBox {
        anchors.verticalCenter: parent?.verticalCenter
        checked: page.net.hasWifi ? page.net.wifiOn && !page.net.flight : page.net.on
        name: page.net.hasWifi ? "Wi-Fi" : page.host.say("network")
        onActivated: page.net.toggle()
    }

    onAskingChanged: if (asking === "") host.forceActiveFocus()
    Component.onCompleted: net.scan()
    Timer {
        interval: 10200 // as often as Plasma does it, and only while this list is on the screen
        repeat: true
        running: page.host.applet.expanded && page.asking === ""
        onTriggered: page.net.scan()
    }
    Connections {
        target: page.net
        function onFailed(reason) { page.host.failure = page.tried; }
    }

    ListRow {
        Layout.fillWidth: true
        visible: page.net.signIn
        sign: "globe"
        title: page.host.say("signIn")
        trailing: "chevron-right"
        onActivated: { page.net.openSignIn(); page.host.close(); }
    }
    Loader { id: model; visible: false; sourceComponent: page.net.networks }
    Repeater {
        id: list
        model: model.item
        ColumnLayout {
            id: row

            required property var model
            required property int index
            readonly property bool active: page.net.active(model)
            readonly property bool busy: page.net.busy(model)
            readonly property bool asks: page.asking !== "" && page.asking === model.ItemUniqueName
            readonly property bool failed: page.host.failure !== "" && page.host.failure === model.ItemUniqueName

            Layout.fillWidth: true
            spacing: 0

            function press() {
                page.host.failure = "";
                if (active || busy) {
                    page.net.disconnect(model);
                } else if (page.net.asksHere(model)) {
                    page.asking = asks ? "" : model.ItemUniqueName;
                } else {
                    page.tried = model.ItemUniqueName;
                    page.asking = "";
                    page.net.connectTo(model);
                }
            }
            onAsksChanged: {
                page.net.hold(list.model, index, asks);
                if (asks) {
                    field.forceActiveFocus();
                }
            }

            ListRow {
                Layout.fillWidth: true
                implicitHeight: 48
                title: row.model.ItemUniqueName
                sign: page.net.isWifi(row.model) ? " " : page.net.isWired(row.model) ? "wired" : page.net.isVpn(row.model) ? "shield" : "network-share"
                chosen: row.active
                trailing: page.net.isWifi(row.model) && !page.net.open(row.model) ? "lock" : ""
                line: row.failed ? page.host.say("notConnected")
                    : row.busy ? page.host.say("connecting")
                    : row.active ? page.host.say("connected")
                    : row.model.Uuid ? page.host.say("saved")
                    : !page.net.isWifi(row.model) ? page.host.say("off")
                    : [page.host.say(page.net.open(row.model) ? "openNetwork" : "protectedNetwork"), row.model.Signal < 35 ? page.host.say("weak") : ""].filter(t => t !== "").join(", ")
                onActivated: row.press()
                WifiSign {
                    x: 8
                    anchors.verticalCenter: parent.verticalCenter
                    visible: page.net.isWifi(row.model)
                    strength: row.model.Signal
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 40
                Layout.topMargin: 4
                Layout.bottomMargin: 12
                visible: row.asks
                spacing: 8
                PlasmaExtras.PasswordField {
                    id: field
                    Layout.fillWidth: true
                    Layout.preferredHeight: 36
                    placeholderText: page.host.say("password")
                    font.pixelSize: 13
                    Accessible.name: `${placeholderText}, ${row.model.ItemUniqueName}`
                    validator: RegularExpressionValidator {
                        regularExpression: page.net.wep(row.model) ? /^(?:.{5}|[0-9a-fA-F]{10}|.{13}|[0-9a-fA-F]{26})$/ : /^.{8,64}$/
                    }
                    onAccepted: {
                        page.tried = row.model.ItemUniqueName;
                        const password = text;
                        text = "";
                        page.asking = "";
                        page.net.connectTo(row.model, password);
                    }
                    Keys.onEscapePressed: page.asking = ""
                }
                // Nobody sees what is typed, so the letters of the keyboard stand beside it.
                Press {
                    readonly property var layouts: page.host.backends.layouts
                    Layout.preferredWidth: 36
                    Layout.preferredHeight: 36
                    visible: (layouts?.letters ?? "") !== ""
                    name: visible ? page.host.say("layout", layouts.list[layouts.current].longName) : ""
                    onActivated: { layouts.choose((layouts.current + 1) % layouts.list.length); field.forceActiveFocus(); }
                    PanelText { anchors.centerIn: parent; text: page.host.backends.layouts?.letters ?? "" }
                }
                PushButton {
                    implicitHeight: 36
                    main: true
                    text: page.host.say("connect")
                    enabled: field.acceptableInput
                    onActivated: field.accepted()
                }
            }
        }
    }
    Hint {
        Layout.topMargin: 8
        visible: list.count === 0 || (page.net.hasWifi && !page.net.wifiOn)
        text: page.net.flight ? page.host.say("flight") : page.net.hasWifi && !page.net.wifiOn ? page.host.say("wifiOff") : page.net.hasWifi ? page.host.say("searching") : page.host.say("noNetwork")
    }
}
