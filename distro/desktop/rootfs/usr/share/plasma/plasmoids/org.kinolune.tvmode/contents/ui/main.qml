// SPDX-License-Identifier: MPL-2.0
//
// The way back to the television, at the end of the panel (DSN-023, DSN-078).
// Its word and its tooltip are those of the applet, metadata.json. When programs are open it asks
// first, because all of them close; with none it goes at once.
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support
import org.kde.plasma.plasmoid

import org.kinolune.panel

import "words.js" as Words

PlasmoidItem {
    id: root

    preferredRepresentation: compactRepresentation
    hideOnWindowDeactivate: true
    // The whole height of the panel takes the press; Cell draws its plate of 48 in the middle.
    Plasmoid.constraintHints: Plasmoid.CanFillArea
    readonly property Block block: Block {
        // With the word, and the sign alone.
        sizes: [22 + 10 + Math.ceil(word.implicitWidth) + 30, Look.cell]
    }
    toolTipMainText: Plasmoid.metaData.name
    toolTipSubText: Plasmoid.metaData.description

    function say(key, ...values) { return Speech.say(Words.words, Qt.locale().name, key, ...values); }
    // Programs with a window. When the list of Plasma does not load we do not know, and ask.
    readonly property int open: programs.status === Loader.Error ? -1 : programs.item?.count ?? 0
    Loader { id: programs; visible: false; source: "BackendPrograms.qml" }

    function press() {
        if (expanded || open !== 0) {
            expanded = !expanded;
        } else {
            go();
        }
    }
    // The programs close first, and only then the desktop. Left to itself Plasma ends the session
    // two minutes after it asked about an unsaved document, and the document is lost; here nothing
    // happens in that case: the person stays where the question is.
    function go() {
        expanded = false;
        if (open > 0) {
            leaving.restart();
            programs.item.closeAll();
        } else {
            leave();
        }
    }
    onOpenChanged: if (open === 0 && leaving.running) leave()
    Timer { id: leaving; interval: 120000 }
    function leave() {
        leaving.stop();
        // The session asks nothing here: kinolune-session-select closes it in order.
        command.connectSource("/usr/bin/kinolune-session-select tv");
    }

    // The width of the word is known also when it is not shown: the panel asks before it chooses.
    PanelText {
        id: word
        visible: false
        text: Plasmoid.metaData.name
    }

    P5Support.DataSource {
        id: command
        engine: "executable"
        onNewData: source => disconnectSource(source)
    }

    compactRepresentation: Cell {
        id: button

        // Under the pointer the whole button is silver: it changes the whole screen.
        readonly property color ink: well.filled ? Kirigami.Theme.backgroundColor : Kirigami.Theme.textColor

        Layout.minimumWidth: vertical ? 0 : root.block.sizes[root.block.level]
        Layout.preferredWidth: vertical ? -1 : Layout.minimumWidth
        Layout.maximumWidth: vertical ? Infinity : Layout.minimumWidth
        radius: root.block.cellRadius
        name: Plasmoid.metaData.name
        description: Plasmoid.metaData.description
        well.raised: root.block.wells
        well.open: root.expanded
        well.filled: containsMouse && !pressed && !root.expanded

        onActivated: root.press()

        Row {
            id: line
            height: parent.height
            spacing: 10

            Glyph {
                anchors.verticalCenter: parent.verticalCenter
                name: "television"
                size: 22
                color: button.ink
            }
            PanelText {
                anchors.verticalCenter: parent.verticalCenter
                visible: !button.vertical && root.block.level === 0
                text: Plasmoid.metaData.name
                color: button.ink
            }
        }
    }

    fullRepresentation: PopupFrame {
        id: card

        block: root.block
        contentWidth: 332
        padding: 20
        spacing: 0
        focus: true
        // Enter goes, Escape stays (Plasma closes the popup). A key that is still held from the
        // press that opened this card does not count.
        Keys.onPressed: event => {
            if ([Qt.Key_Enter, Qt.Key_Return, Qt.Key_Select].includes(event.key)) {
                event.accepted = true;
                if (!event.isAutoRepeat) {
                    root.go();
                }
            } else if (event.key === Qt.Key_Left) {
                stay.forceActiveFocus(Qt.TabFocusReason);
            } else if (event.key === Qt.Key_Right || event.key === Qt.Key_Down) {
                go.forceActiveFocus(Qt.TabFocusReason);
            }
        }
        Accessible.role: Accessible.Dialog
        Accessible.name: question.text
        Accessible.description: why.text

        PanelText {
            id: question
            Layout.fillWidth: true
            role: "heading"
            font.pixelSize: 17
            lineHeight: 24
            wrapMode: Text.Wrap
            text: root.say("question")
        }
        PanelText {
            id: why
            Layout.fillWidth: true
            Layout.topMargin: 6
            Layout.bottomMargin: 18
            role: "body"
            font.pixelSize: 14
            color: Look.second(Kirigami.Theme.textColor)
            wrapMode: Text.Wrap
            text: (root.open > 0 ? root.say("close", root.open) + " " : "") + root.say("documents")
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            uniformCellSizes: true
            PushButton { id: stay; Layout.fillWidth: true; text: root.say("stay"); onActivated: root.expanded = false }
            PushButton { id: go; Layout.fillWidth: true; main: true; text: root.say("go"); onActivated: root.go() }
        }
    }
}
