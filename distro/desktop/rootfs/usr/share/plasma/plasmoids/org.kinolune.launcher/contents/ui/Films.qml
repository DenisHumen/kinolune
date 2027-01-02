// SPDX-License-Identifier: MPL-2.0
import QtCore
import QtQuick
import Qt.labs.folderlistmodel

import org.kde.plasma.plasma5support as P5Support

import "search.js" as Search

// What the app offers to go on with: two files in ~/.local/state/kinolune, their form is in
// clients/flutter/app/lib/platform/desktop_panel.dart. The folder is watched, nothing is polled.
Item {
    id: films

    visible: false
    property var titles: []
    readonly property string folder: (StandardPaths.writableLocation(StandardPaths.GenericStateLocation) + "/kinolune").replace("file://", "")

    property bool there: false

    function read() {
        const quoted = "'" + folder.replace(/'/g, "'\\''") + "'";
        // The tail is another for every reading, or the engine takes it for the same one.
        reader.connectSource(`mkdir -p ${quoted}; cd ${quoted} && cat panel.json 2>/dev/null; printf '\\n\\036\\n'; cat ${quoted}/continue.json 2>/dev/null # ${Date.now()}`);
    }
    Component.onCompleted: read()

    P5Support.DataSource {
        id: reader
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source);
            // Only a folder that exists can be watched, so the first reading makes it.
            films.there = true;
            const [panel, titles] = String(data.stdout).split("\x1e");
            // Off in the settings of the app, or a children's profile: no titles at all.
            const shown = Search.read(panel, 1)?.slot === "shown";
            const now = shown ? Search.titles(Search.read(titles ?? "", 1)) : [];
            if (JSON.stringify(now) !== JSON.stringify(films.titles)) {
                films.titles = now;
            }
        }
    }
    Instantiator {
        active: films.there
        model: FolderListModel {
            folder: films.there ? "file://" + films.folder : ""
            nameFilters: ["continue.json", "panel.json"]
            showDirs: false
            onCountChanged: Qt.callLater(films.read)
        }
        delegate: QtObject {
            required property date fileModified
            onFileModifiedChanged: Qt.callLater(films.read)
        }
    }
}
