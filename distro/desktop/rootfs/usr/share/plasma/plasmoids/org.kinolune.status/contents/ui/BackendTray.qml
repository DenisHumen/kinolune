// SPDX-License-Identifier: MPL-2.0
import QtQml
import QtQuick

import org.kde.kitemmodels as Models
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

// Programs of other people that live in the tray. Plasma talks to them only through its own tray,
// so that one stays in the panel, unseen behind this block (org.kinolune.panel), and is asked here.
// It also brings up the notices and remembers the clipboard.
QtObject {
    id: programs

    property var tray: null
    readonly property int count: rows.count

    // What this block and the clock show themselves.
    readonly property var ours: [
        "volume", "networkmanagement", "bluetooth", "battery", "brightness", "notifications", "keyboardlayout", "mediacontroller",
        "cameraindicator", "clipboard", "manage-inputmethod"
    ].map(name => `org.kde.plasma.${name}`)

    function find() { tray = Plasmoid.containment.applets.find(applet => applet.pluginName === "org.kde.plasma.systemtray") ?? null; }
    onTrayChanged: rows.sourceModel = tray?.systemTrayModel ?? null
    Component.onCompleted: find()
    readonly property Connections watch: Connections {
        target: Plasmoid.containment
        function onAppletAdded() { Qt.callLater(programs.find); }
        function onAppletRemoved() { Qt.callLater(programs.find); }
    }

    readonly property Models.KSortFilterProxyModel rows: Models.KSortFilterProxyModel {
        filterRowCallback: (row, parent) => {
            const model = programs.tray.systemTrayModel;
            const get = name => model.data(model.index(row, 0, parent), model.Models.KRoleNames.role(name));
            if (get("itemType") !== "Plasmoid") {
                return true;
            }
            return get("effectiveStatus") === PlasmaCore.Types.ActiveStatus && !programs.ours.includes(get("itemId"));
        }
    }

    function name(item) {
        return item.Title || item.ToolTipTitle || item.name || item.applet?.Plasmoid?.title || item.Id || "";
    }
    // One short line; programs send paragraphs and markup as well.
    function news(item) {
        const text = item.ToolTipSubTitle || item.message || item.applet?.toolTipSubText || "";
        return String(text).replace(/<br ?\/?>/g, "\n").replace(/<[^>]*>/g, "").trim().split("\n")[0];
    }
    function picture(item) {
        const calls = item.status === PlasmaCore.Types.NeedsAttentionStatus;
        return (calls && (item.AttentionIcon || item.AttentionIconName)) || item.Icon || item.IconName || item.icon || item.applet?.Plasmoid?.icon || "application-x-executable";
    }
    function calls(item) { return item.status === PlasmaCore.Types.NeedsAttentionStatus; }
    function source(row) {
        let index = rows.index(row, 0);
        while (index.valid && index.model.mapToSource) {
            index = index.model.mapToSource(index);
        }
        return index;
    }

    // "at" is the row in our popup: a menu opens beside it. True: our popup may close now.
    function open(item, row, at) {
        if (item.itemType === "Plasmoid") {
            item.applet?.Plasmoid.activated();
        } else if (item.itemType === "BackgroundApp") {
            const index = source(row);
            index.model.openBackgroundApp(index);
        } else if (item.ItemIsMenu) {
            tray.openContextMenu(item.DataEngineSource, tray.popupPosition(at, at.width / 2, 0), at);
            return false;
        } else {
            tray.activate(item.DataEngineSource, tray.popupPosition(at, at.width / 2, 0), at);
        }
        return true;
    }
    function menu(item, row, at, x, y) {
        if (item.itemType === "StatusNotifier") {
            tray.openContextMenu(item.DataEngineSource, tray.popupPosition(at, x, y), at);
        } else if (item.itemType === "Plasmoid") {
            tray.showPlasmoidMenu(item.applet, 0, 0);
        }
    }
}
