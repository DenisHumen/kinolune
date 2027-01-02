// SPDX-License-Identifier: MPL-2.0
//
// What our app has written for the panel in $XDG_STATE_HOME/kinolune: the unfinished titles and
// whether there is a library. The format is described in the app, desktop_panel.dart.
import QtQml

import org.kinolune.programs

QtObject {
    readonly property var titles: continueFile.content.titles ?? []
    // shown, off (only what plays) or child (nothing at all).
    readonly property string slot: panelFile.content.slot ?? "shown"
    // No file: the app was never started here.
    readonly property bool empty: (panelFile.content.library ?? "empty") === "empty"

    function start() { ProgramInfo.run("applications:app.kinolune.desktop"); }
    // Straight to our app: the way over the system asks a portal, which may not be there.
    function open(link) { ProgramInfo.open("applications:app.kinolune.desktop", link); }

    readonly property StateFile continueFile: StateFile { path: "kinolune/continue.json" }
    readonly property StateFile panelFile: StateFile { path: "kinolune/panel.json" }
}
