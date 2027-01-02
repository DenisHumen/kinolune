// SPDX-License-Identifier: MPL-2.0
//
// State of the computer (DSN-078): docs/design/os-v3/panel/README.md, section 8. One button with
// the signs that have a cause to be there, and one popup for everything behind them.
import QtQuick
import QtQuick.Layouts

import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

import org.kinolune.panel

import "words.js" as Words

PlasmoidItem {
    id: root

    // Every private module of Plasma in a file of its own: what does not load is null, and its
    // part of the state is simply not there.
    readonly property Backends backends: Backends { silent: root.expanded }
    readonly property bool works: backends.sound !== null || backends.network !== null

    readonly property Block block: Block {
        sizes: [Math.max(Look.cell, Math.ceil(root.compactRepresentationItem?.length ?? 120) + 28)]
    }

    function say(key, ...values) { return Speech.say(Words.words, Qt.locale().name, key, ...values); }

    preferredRepresentation: compactRepresentation
    Plasmoid.constraintHints: Plasmoid.CanFillArea
    Plasmoid.status: !works ? PlasmaCore.Types.HiddenStatus : expanded ? PlasmaCore.Types.RequiresAttentionStatus : PlasmaCore.Types.ActiveStatus
    Plasmoid.onSecondaryActivated: backends.sound?.silence()
    hideOnWindowDeactivate: true

    // What is going on, in words: the tooltip and a screen reader.
    readonly property string people: {
        const count = backends.server?.watching ?? 0, who = ["", "one", "two", "three", "four"][count];
        return count === 0 ? "" : say("watching", count).replace(/\d+/, who ? say(who) : say("people", count));
    }
    readonly property string sounds: !backends.sound?.present ? "" : backends.sound.muted ? say("muted") : say("volume", backends.sound.percent)
    readonly property string net: {
        const n = backends.network;
        return !n ? "" : n.connecting ? say("connecting") : n.wired ? say("wiredNetwork") : n.wifi ? say("wifiNetwork", n.ssid).trim() : say("noNetworkShort");
    }
    readonly property string cells: !backends.power?.battery ? "" : say(backends.power.charging ? "charging" : "battery", backends.power.percent)
    readonly property var lines: [
        (backends.sound?.recording > 0 || backends.camera?.camera || backends.camera?.screen) ? say("capture") : "", people, sounds, net, cells
    ].filter(line => line !== "")
    function large(text) { return text.charAt(0).toUpperCase() + text.slice(1); }

    toolTipMainText: say("state")
    toolTipSubText: lines.map(large).concat(backends.sound?.present ? say("hint") : []).join("\n")
    toolTipTextFormat: Text.PlainText

    // The layouts, as in the sign of Plasma that we stand for.
    Instantiator {
        model: (root.backends.layouts?.list.length ?? 0) > 1 ? root.backends.layouts.list : []
        PlasmaCore.Action {
            required property int index
            required property var modelData
            text: root.say("layout", modelData.longName)
            checkable: true
            checked: root.backends.layouts?.current === index
            onTriggered: {
                root.backends.layouts.choose(index);
                checked = Qt.binding(() => root.backends.layouts?.current === index);
            }
        }
        onObjectAdded: Qt.callLater(list)
        onObjectRemoved: Qt.callLater(list)
        function list() { Plasmoid.contextualActions = Array.from({ length: count }, (_, i) => objectAt(i)); }
    }

    compactRepresentation: Cell {
        id: cell

        readonly property real length: signs.implicitWidth
        property real turned: 0

        name: root.say("state")
        description: root.lines.map((line, i) => i === 0 ? root.large(line) : line).join(", ")
        radius: root.block.cellRadius
        well.open: root.expanded
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
        Layout.minimumWidth: vertical ? 0 : root.block.sizes[0]
        Layout.preferredWidth: vertical ? -1 : Layout.minimumWidth
        Layout.maximumWidth: vertical ? Infinity : Layout.minimumWidth
        onActivated: root.expanded = !root.expanded
        onPressed: mouse => { if (mouse.button === Qt.MiddleButton) root.backends.sound?.silence(); }
        onWheel: wheel => {
            turned += wheel.angleDelta.y || -wheel.angleDelta.x;
            while (Math.abs(turned) >= 120) {
                turned > 0 ? root.backends.sound?.up() : root.backends.sound?.down();
                turned -= 120 * Math.sign(turned);
            }
        }

        Row {
            id: signs
            height: parent.height
            spacing: 14

            component Sign: Glyph {
                anchors.verticalCenter: parent.verticalCenter
                size: 20
            }
            Sign { name: "microphone"; visible: (root.backends.sound?.recording ?? 0) > 0 }
            Sign { name: "camera"; visible: root.backends.camera?.camera ?? false }
            Sign { name: "capture"; visible: root.backends.camera?.screen ?? false }
            PanelText {
                anchors.verticalCenter: parent.verticalCenter
                visible: text !== ""
                text: root.backends.layouts?.letters ?? ""
                font.letterSpacing: 0.13
            }
            Row {
                anchors.verticalCenter: parent.verticalCenter
                visible: (root.backends.server?.watching ?? 0) > 0
                spacing: 5
                Glyph { name: "cast"; size: 20 }
                PanelText { anchors.verticalCenter: parent.verticalCenter; text: root.backends.server?.watching ?? "" }
            }
            Sign {
                visible: root.backends.sound?.present ?? false
                name: root.backends.sound?.muted ? "volume-mute" : "volume"
            }
            NetworkSign {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.backends.network !== null
                network: root.backends.network
            }
            Row {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.backends.power?.battery ?? false
                spacing: 6
                BatterySign {
                    anchors.verticalCenter: parent.verticalCenter
                    percent: root.backends.power?.percent ?? 0
                    charging: root.backends.power?.charging ?? false
                }
                PanelText {
                    anchors.verticalCenter: parent.verticalCenter
                    font.weight: Font.Medium
                    text: `${root.backends.power?.percent ?? 0}\u00a0%`
                }
            }
        }
    }

    fullRepresentation: StatePopup { applet: root }

    Component.onCompleted: Plasmoid.removeInternalAction?.("configure")
}
