// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.plasma.private.kicker as Kicker
import org.kde.plasma.plasmoid

// The only file that knows the module of the stock menu: programs, the pinned ones and KRunner.
Item {
    id: backend

    required property var applet
    property string query
    readonly property var pinned: root.favoritesModel
    property var all: null
    readonly property bool busy: finders.some(f => f.source.querying)
    // What stands above the other groups has come: nothing slower can take its place.
    readonly property bool firstKnown: !programsFinder.source.querying && !sumFinder.source.querying
    signal changed // other results

    visible: false

    Kicker.RootModel {
        id: root
        autoPopulate: false
        appletInterface: backend.applet
        flat: true
        sorted: true
        showAllApps: true
        showAllAppsCategorized: false
        showTopLevelItems: true
        showSeparators: false
        showRootSeparator: false
        showFavoritesPlaceholder: false
        showRecentApps: false
        showRecentDocs: false
        showPowerSession: false
        highlightNewlyInstalledApps: true
        onRefreshed: backend.all = modelForRow(0)
        Component.onCompleted: {
            favoritesModel.initForClient("org.kinolune.launcher.favorites.instance-" + Plasmoid.id);
            refresh();
        }
    }
    // Which row of "all" is which program; made when it is needed and dropped again.
    function rowsById() {
        names.active = true;
        const rows = new Map();
        for (let i = 0; i < names.count; i++) {
            rows.set(names.objectAt(i).model.favoriteId, i);
        }
        names.active = false;
        return rows;
    }
    Instantiator {
        id: names
        active: false
        model: backend.all
        delegate: QtObject { required property var model }
    }
    // The first programs, once: those of a person who came from the stock menu are there already.
    onAllChanged: if (!Plasmoid.configuration.seeded) Qt.callLater(seed)
    function seed() {
        const there = rowsById();
        if (Plasmoid.configuration.seeded || there.size === 0) {
            return;
        }
        if (pinned.count < 1) {
            pinned.portOldFavorites(Plasmoid.configuration.first.map(id => "applications:" + id).filter(id => there.has(id)));
        }
        Plasmoid.configuration.seeded = true;
    }
    // A link of a program, as a document of it: then the window comes to the front, which a
    // command cannot do. false: there is no such program in the list.
    function openWith(id, link) {
        const row = rowsById().get("applications:" + id);
        return row !== undefined && all.trigger(row, "_kicker_recentDocument", [link, ""]);
    }

    function trigger(model, row, id, argument) {
        return model.trigger(row, id ?? "", argument ?? null);
    }
    function isPinned(id) { return pinned.isFavorite(id); }
    function pin(id) { pinned.addFavorite(id); }
    function unpin(id) { pinned.removeFavorite(id); }
    function move(from, to) {
        if (from !== to && to >= 0 && to < pinned.count) {
            pinned.moveRow(from, to);
        }
    }

    // One model for each runner: then a group never has rows of another one, and a runner that a
    // person switched off in the settings of search is simply empty.
    component Finder: Item {
        id: finder
        required property string runner
        property alias source: source
        property alias rows: rows
        Kicker.RunnerModel {
            id: source
            appletInterface: backend.applet
            favoritesModel: root.favoritesModel
            mergeResults: false
            runners: [finder.runner]
            query: backend.query
            onQueryFinished: backend.changed()
        }
        Instantiator {
            id: rows
            model: source.count > 0 ? source.modelForRow(0) : null
            delegate: QtObject {
                required property var model
                required property int index
            }
            onObjectAdded: backend.changed()
            onObjectRemoved: backend.changed()
        }
        function list() {
            const out = [];
            for (let i = 0; i < rows.count; i++) {
                const row = rows.objectAt(i);
                if (row) {
                    out.push({
                        title: row.model.display ?? "", sub: row.model.description ?? "", icon: row.model.decoration,
                        url: String(row.model.url ?? ""), id: row.model.favoriteId ?? "",
                        actions: () => row.model.actionList ?? [],
                        run: (id, argument) => backend.trigger(rows.model, row.index, id, argument)
                    });
                }
            }
            return out;
        }
    }
    readonly property list<Item> finders: [programsFinder, filesFinder, recentFinder, placesFinder, settingsFinder, sessionFinder, sumFinder]
    Finder { id: programsFinder; runner: "krunner_services" }
    Finder { id: filesFinder; runner: "baloosearch" }
    Finder { id: recentFinder; runner: "krunner_recentdocuments" }
    Finder { id: placesFinder; runner: "krunner_placesrunner" }
    Finder { id: settingsFinder; runner: "krunner_systemsettings" }
    Finder { id: sessionFinder; runner: "krunner_sessions" }
    Finder { id: sumFinder; runner: "calculator" }

    function found() {
        const seen = new Set();
        const files = [...placesFinder.list(), ...recentFinder.list(), ...filesFinder.list()].filter(f => {
            const key = f.url || f.title;
            return !seen.has(key) && seen.add(key);
        });
        return { programs: programsFinder.list(), files: files, settings: [...settingsFinder.list(), ...sessionFinder.list()], sum: sumFinder.list() };
    }
}
