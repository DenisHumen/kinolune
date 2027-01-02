// SPDX-License-Identifier: MPL-2.0
//
// The panel of Kinolune OS Desktop (DSN-079): it owns the applets, and PanelHost of our module
// puts them where the chosen view wants them. This file uses nothing but Plasma: when our module
// does not load, it takes the background of Plasma and lines the applets up as a stock panel does.
// The applets are the same as in a stock panel, spacers included, so a guard of the session can
// also give the whole panel back to Plasma (kinolune-panel-guard).
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

ContainmentItem {
    id: root

    readonly property bool upright: Plasmoid.formFactor === PlasmaCore.Types.Vertical
    // Views are made for a panel along the lower or the upper edge.
    readonly property bool ours: host.status === Loader.Ready && !upright
    readonly property var roles: ({
        "org.kinolune.launcher": "menu", "org.kde.plasma.kickoff": "menu", "org.kde.plasma.kicker": "menu",
        "org.kde.plasma.kickerdash": "menu", "org.kinolune.film": "film",
        "org.kinolune.tasks": "tasks", "org.kde.plasma.icontasks": "tasks", "org.kde.plasma.taskmanager": "tasks",
        "org.kinolune.status": "state", "org.kde.plasma.systemtray": "state",
        "org.kinolune.clock": "clock", "org.kde.plasma.digitalclock": "clock",
        "org.kinolune.tvmode": "tvmode", "org.kde.plasma.panelspacer": "spacer"
    })
    readonly property var order: ["menu", "film", "tasks", "state", "clock", "tvmode"]

    Layout.fillWidth: true
    Layout.fillHeight: true
    Layout.preferredWidth: 640
    Layout.preferredHeight: 56
    Plasmoid.backgroundHints: ours ? PlasmaCore.Types.NoBackground : PlasmaCore.Types.DefaultBackground

    property var slots: []

    Containment.onAppletAdded: applet => take(applet)
    function take(applet) {
        if (slots.some(s => s.applet === root.itemFor(applet))) {
            return;
        }
        const slot = place.createObject(stage, { applet: root.itemFor(applet), role: roles[applet.pluginName] ?? "" });
        // Tab goes through the children as they stand here, so they stand as in the panel. The
        // layout adds them in order; what a person adds later finds its place.
        const rank = role => role === "" ? order.indexOf("state") - 0.5 : order.indexOf(role);
        const after = slots.findIndex(s => s.role !== "spacer" && rank(s.role) > rank(slot.role));
        const now = slots.slice();
        now.splice(after < 0 || slot.role === "spacer" ? now.length : after, 0, slot);
        if (now[now.length - 1] !== slot) {
            now.forEach(s => s.parent = null);
            now.forEach(s => s.parent = stage);
        }
        slots = now;
        save();
    }
    Containment.onAppletRemoved: applet => {
        const slot = slots.find(s => s.applet === root.itemFor(applet));
        if (slot) {
            slots = slots.filter(s => s !== slot);
            slot.applet.parent = root;
            slot.destroy();
            save();
        }
    }
    // The order that a stock panel would read, if this one is taken away.
    function save() {
        Plasmoid.configuration.AppletOrder = slots.map(s => s.applet.Plasmoid.id).join(";");
    }

    // What PanelHost may know about a block.
    readonly property var blocks: slots.filter(s => s.shown && s.role !== "spacer").map(s => ({
        id: s.applet.Plasmoid.id, role: s.role, sizes: s.sizes, least: s.least, grain: s.block?.grain ?? 1, item: s
    }))
    onBlocksChanged: if (!ours) Qt.callLater(lineUp)
    onOursChanged: Qt.callLater(lineUp)
    onWidthChanged: if (!ours) Qt.callLater(lineUp)
    onHeightChanged: if (!ours) Qt.callLater(lineUp)

    // Without our module: one after another, the spacers share what is left.
    function lineUp() {
        if (ours) {
            slots.forEach(s => { s.y = 0; s.height = Qt.binding(() => stage.height); });
            return;
        }
        const along = upright ? "height" : "width", at = upright ? "y" : "x", across = upright ? "width" : "height";
        const line = slots.filter(s => s.shown), gap = Kirigami.Units.smallSpacing;
        const length = s => upright ? Math.max(s.applet.Layout.minimumHeight, s.applet.Layout.preferredHeight, width) : s.sizes[0];
        const springy = line.filter(s => s.role === "spacer");
        const rest = root[along] - 2 * gap - line.filter(s => s.role !== "spacer").reduce((sum, s) => sum + length(s) + gap, 0);
        let from = gap;
        for (const s of line) {
            s.view = s.shape = null;
            s.level = 0;
            s.room = -1;
            s[at] = Math.round(from);
            s[along] = s.role === "spacer" ? Math.max(0, rest / springy.length - gap) : length(s);
            s[upright ? "x" : "y"] = 0;
            s[across] = Qt.binding(() => stage[across]);
            from += s[along] + gap;
        }
    }

    Item {
        id: stage
        anchors.fill: parent
        z: 1
    }
    Loader {
        id: host
        anchors.fill: parent
        source: "Ours.qml"
        visible: root.ours
    }
    Binding {
        target: host.item
        property: "blocks"
        value: root.blocks
        when: root.ours
    }
    Binding {
        target: host.item
        property: "opaque"
        value: (Plasmoid.containmentDisplayHints & PlasmaCore.Types.ContainmentPrefersOpaqueBackground) !== 0
        when: host.item !== null
    }
    Binding {
        target: host.item
        property: "lift"
        // The view of the shell around us moves the panel; its number keeps us in step with it.
        value: root.parent?.parent?.floatingness ?? 1
        when: host.item !== null
    }

    Component {
        id: place
        Item {
            id: slot

            required property Item applet
            required property string role
            // Written by PanelHost, handed on to a block of ours; a stock applet has none of them.
            property int level: 0
            property real room: -1
            property bool low: false
            property var view: null
            property var shape: null

            // The tray of Plasma behind our state: it knows the programs that live in a tray, brings
            // up the notices and the clipboard, and opens what our block hands over to it. It lies
            // where the block lies, unseen, so that its popups come up there.
            readonly property Item before: applet?.Plasmoid.pluginName === "org.kde.plasma.systemtray" ? root.slots.find(s => s !== slot && s.role === "state" && s.block && s.shown) ?? null : null
            readonly property bool shown: applet !== null && applet.Plasmoid.status !== PlasmaCore.Types.HiddenStatus && before === null
            readonly property var block: applet?.block?.sizes?.length > 0 ? applet.block : null // Block.qml of our module
            readonly property bool fills: applet !== null && (applet.Plasmoid.constraintHints & Plasmoid.CanFillArea)
            readonly property real edge: fills ? 0 : Math.max(0, Math.min(4, (root.height - 22) / 2))
            readonly property var sizes: {
                if (block) {
                    return block.sizes;
                }
                const layout = applet?.Layout;
                const wide = Math.max(layout?.minimumWidth ?? 0, layout?.preferredWidth ?? 0);
                return [Math.ceil(wide > 0 ? wide : root.height - 2 * edge)];
            }
            readonly property real least: block ? block.least : Math.max(48, applet?.Layout.minimumWidth ?? 0)

            visible: shown
            height: stage.height
            Binding { target: slot; property: "x"; value: slot.before?.x ?? 0; when: slot.before !== null; restoreMode: Binding.RestoreNone }
            Binding { target: slot; property: "width"; value: slot.before?.width ?? 0; when: slot.before !== null; restoreMode: Binding.RestoreNone }

            onLevelChanged: if (block) block.level = level
            onLowChanged: if (block) block.low = low
            onRoomChanged: if (block) block.room = room
            onViewChanged: if (block) block.view = view
            onShapeChanged: if (block) block.shape = shape
            onBlockChanged: if (block) { block.level = level; block.room = room; block.low = low; block.view = view; block.shape = shape; }
            Component.onCompleted: {
                applet.parent = slot;
                applet.anchors.fill = slot;
                applet.anchors.topMargin = Qt.binding(() => root.upright ? 0 : slot.edge);
                applet.anchors.bottomMargin = Qt.binding(() => root.upright ? 0 : slot.edge);
                applet.visible = true;
            }
        }
    }

    // The views in the menu of the right button.
    Instantiator {
        id: menu
        model: root.ours ? host.item.choices : []
        PlasmaCore.Action {
            required property var modelData
            text: host.item.say("view").replace("%1", modelData.name)
            icon.name: "view-choose"
            checkable: true
            checked: host.item?.viewId === modelData.id
            onTriggered: {
                host.item.choose(modelData.id);
                checked = Qt.binding(() => host.item?.viewId === modelData.id);
            }
        }
        onObjectAdded: Qt.callLater(list)
        onObjectRemoved: Qt.callLater(list)
        function list() {
            Plasmoid.contextualActions = Array.from({ length: count }, (_, i) => objectAt(i)).concat(count ? [look, line] : []);
        }
    }
    PlasmaCore.Action {
        id: look
        text: root.ours ? host.item.say("look") : ""
        icon.name: "preferences-desktop-theme-global"
        onTriggered: settings.item?.openSystemSettings("kcm_kinolune_look")
    }
    Loader {
        // A file of its own, as everything that is not the panel itself.
        id: settings
        visible: false
        active: root.ours
        source: "BackendSettings.qml"
    }
    PlasmaCore.Action {
        id: line
        isSeparator: true
    }

    Component.onCompleted: {
        // Those that were there before this file was read.
        const saved = String(Plasmoid.configuration.AppletOrder).split(";");
        const rank = applet => saved.includes(String(applet.id)) ? saved.indexOf(String(applet.id)) : saved.length;
        Array.from(Containment.applets).sort((a, b) => rank(a) - rank(b) || a.id - b.id).forEach(take);
        Plasmoid.internalAction("configure").visible = Qt.binding(() => !Plasmoid.immutable);
    }
}
