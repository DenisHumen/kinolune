// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PC3

import "words.js" as Words

// The menu when our module does not load: programs in a plain list and the way out, drawn by
// Plasma. "root" is main.qml.
ColumnLayout {
    id: spare

    readonly property var programs: loader.item
    function say(key) { return Words.say(key, Qt.locale().name); }

    function first() {
        for (let i = 0; i < list.count; i++) {
            const item = list.itemAtIndex(i);
            if (item?.visible) {
                item.clicked();
                return;
            }
        }
    }

    Layout.minimumWidth: 360
    Layout.minimumHeight: 440
    Layout.preferredWidth: 360
    Layout.preferredHeight: 440

    Connections {
        target: root
        function onExpandedChanged() {
            field.clear();
            field.forceActiveFocus();
        }
    }
    Loader {
        id: loader
        Layout.maximumHeight: 0
        Component.onCompleted: setSource("BackendPrograms.qml", { applet: root })
    }
    PC3.TextField {
        id: field
        Layout.fillWidth: true
        focus: true
        placeholderText: spare.say("programs")
        Accessible.name: placeholderText
        onAccepted: spare.first()
    }
    PC3.ScrollView {
        Layout.fillWidth: true
        Layout.fillHeight: true
        ListView {
            id: list
            model: spare.programs?.all ?? null
            cacheBuffer: 10000
            delegate: PC3.ItemDelegate {
                required property var model
                required property int index
                width: ListView.view.width
                visible: String(model.display).toLowerCase().includes(field.text.toLowerCase())
                height: visible ? implicitHeight : 0
                icon.name: String(model.decoration)
                text: model.display
                onClicked: {
                    spare.programs.trigger(list.model, index);
                    root.expanded = false;
                }
            }
        }
    }
    Loader {
        id: session
        source: "BackendSession.qml"
    }
    PC3.Button {
        Layout.alignment: Qt.AlignRight
        visible: session.item !== null
        icon.name: "system-shutdown"
        text: spare.say("leave")
        onClicked: session.item.leave()
    }
}
