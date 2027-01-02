// SPDX-License-Identifier: MPL-2.0
// The colours: every folder of live-wallpaper with films in it. See distro/desktop/README.md, "Живые обои".
pragma Singleton
import QtQuick
import Qt.labs.folderlistmodel

QtObject {
    id: films

    readonly property url folder: "file:///usr/share/kinolune-os/live-wallpaper"
    // The plain picture of the system, while there is no film.
    readonly property url plain: "file:///usr/share/wallpapers/Kinolune/contents/images_dark/3840x2160.svg"
    readonly property bool ready: list.status === FolderListModel.Ready
    property var ids: []

    readonly property FolderListModel list: FolderListModel {
        folder: films.folder
        showFiles: false
        sortField: FolderListModel.Name
        onStatusChanged: films.read()
        onCountChanged: films.read()
    }

    function read(): void {
        const found = [];
        for (let i = 0; i < list.count; i++)
            found.push(list.get(i, "fileName"));
        ids = found;
    }

    // "10-graphite" is shown before "20-dusk" and called graphite.
    function id(wanted: string): string {
        return ids.find(name => name === wanted || name.replace(/^\d+-/, "") === wanted) ?? ids[0] ?? "";
    }

    function still(name: string): url {
        return name ? `${folder}/${name}/still.webp` : plain;
    }

    function film(name: string, file: string): url {
        return name ? `${folder}/${name}/${file}.webm` : "";
    }

    function title(name: string): string {
        const key = name.replace(/^\d+-/, "");
        return Texts.has(key) ? Texts.get(key) : key;
    }
}
