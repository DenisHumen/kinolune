// SPDX-License-Identifier: MPL-2.0
//
// Programs of the panel (DSN-078): docs/design/os-v3/panel/README.md, section 7. One cell is one
// program, one mark under its icon is one window. What does not fit goes into "+N".
// Private modules: org.kde.taskmanager (BackendTasks.qml; without it the block hides),
// org.kde.pipewire (BackendPicture.qml), our org.kinolune.programs (BackendPrograms.qml).
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

import org.kinolune.panel

import "words.js" as Words

PlasmoidItem {
    id: root

    readonly property real step: block.cellWidth + Look.gap
    readonly property real drawnCell: vertical ? Look.cell : block.drawnCellWidth
    readonly property real drawnStep: drawnCell + Look.gap
    readonly property var tasks: tasksLoader.item
    readonly property var programs: programsLoader.item // null without our C++ module
    readonly property int count: tasks?.count ?? 0
    readonly property int most: vertical ? Math.floor((height + Look.gap) / step) : block.room < 0 ? count : Math.max(1, Math.floor((block.room + Look.gap) / step))
    // So many programs have a cell of their own; the rest is behind "+N", which takes a cell too.
    readonly property int shown: count <= most ? count : Math.max(0, most - 1)
    readonly property bool vertical: Plasmoid.formFactor === PlasmaCore.Types.Vertical

    readonly property Block block: Block {
        sizes: [Math.max(Look.cell, root.count * root.step - Look.gap)]
        // One program and "+N".
        least: Math.min(2, Math.max(1, root.count)) * root.step - Look.gap
        grain: root.step
    }
    Plasmoid.constraintHints: Plasmoid.CanFillArea
    // While its list is open a panel that hides itself stays. Not AcceptingInput: with it the panel
    // takes the keyboard, and the list closes at once.
    Plasmoid.status: count === 0 ? PlasmaCore.Types.HiddenStatus
        : tasks.anyTaskDemandsAttention || popup.cell ? PlasmaCore.Types.RequiresAttentionStatus : PlasmaCore.Types.ActiveStatus
    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground
    preferredRepresentation: fullRepresentation
    toolTipMainText: "" // every program has its own
    toolTipSubText: ""

    // Asked here: in a menu Plasmoid is the panel and not this list.
    function settings() { return Plasmoid.internalAction("configure"); }
    function say(key, value) { return Speech.say(Words.words, Qt.locale().name, key, value); }

    Loader {
        id: tasksLoader
        Component.onCompleted: setSource("BackendTasks.qml", { launchers: Plasmoid.configuration.launchers })
    }
    Connections {
        target: root.tasks
        function onPinned() { Plasmoid.configuration.launchers = root.tasks.launcherList; }
    }
    Connections {
        // The menu pins here as well.
        target: Plasmoid.configuration
        function onValueChanged(key, value) {
            if (key === "launchers" && root.tasks && String(value) !== String(root.tasks.launcherList)) {
                root.tasks.launcherList = value;
            }
        }
    }
    Loader {
        id: programsLoader
        source: "BackendPrograms.qml"
    }
    Connections {
        target: root.programs
        function onAsked(place) { root.list?.ask(place); }
    }

    // Another theme, dark or light: the model keeps the same icons, and Kirigami draws one again only
    // when it gets another source. The icons of the theme come a moment after its colours.
    property bool redraw: false
    readonly property color ink: Kirigami.Theme.textColor
    onInkChanged: themed.restart()
    Timer {
        id: themed
        interval: 1500
        onTriggered: {
            root.redraw = true;
            root.redraw = false;
        }
    }

    property Item list: null
    readonly property Popup popup: Popup {
        tasks: root.tasks
        words: root.say
    }

    fullRepresentation: List {
        Layout.minimumWidth: root.vertical ? 0 : root.block.sizes[0]
        Layout.preferredWidth: Layout.minimumWidth
        Layout.maximumWidth: root.vertical ? Infinity : Layout.minimumWidth
        Layout.minimumHeight: root.vertical ? root.block.sizes[0] : 0
        Layout.maximumHeight: root.vertical ? Layout.minimumHeight : Infinity
        Component.onCompleted: root.list = this
    }
}
