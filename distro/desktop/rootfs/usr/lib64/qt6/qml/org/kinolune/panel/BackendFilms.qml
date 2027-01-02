// SPDX-License-Identifier: MPL-2.0
//
// What our app has written for the panel in $XDG_STATE_HOME/kinolune: the unfinished titles and
// whether there is a library. The film slot and the menu load it by Look.file(); it needs our
// module org.kinolune.programs.
import QtQml

import org.kinolune.programs

import "films.js" as Films

QtObject {
    // shown, off (only what plays) or child (nothing at all).
    readonly property string slot: panelFile.content.slot ?? "shown"
    // {id, title, line, part, minutes, picture, link}, three at most; none when they are not to be seen.
    readonly property var titles: slot === "shown" ? Films.titles(continueFile.content) : []
    // No file: the app was never started here.
    readonly property bool empty: (panelFile.content.library ?? "empty") === "empty"

    function start() { ProgramInfo.run("applications:app.kinolune.desktop"); }
    // Straight to our app: the way over the system asks a portal, which may not be there.
    function open(link) { ProgramInfo.open("applications:app.kinolune.desktop", link); }

    readonly property StateFile continueFile: StateFile { path: "kinolune/continue.json" }
    readonly property StateFile panelFile: StateFile { path: "kinolune/panel.json" }
}
