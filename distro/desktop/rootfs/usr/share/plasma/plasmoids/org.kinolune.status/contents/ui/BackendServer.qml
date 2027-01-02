// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.plasma.plasma5support as P5Support

// The server of this computer and how many people watch from it. Asked when the popup opens, and
// once a minute only while the server runs.
QtObject {
    id: server

    property bool here: false
    property int watching: 0
    readonly property string command: "/usr/libexec/kinolune/kinolune-server-watching"

    function ask() { run.connectSource(command); }
    function open() { run.connectSource("/usr/bin/kinolune-server-setup"); }

    readonly property P5Support.DataSource run: P5Support.DataSource {
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source);
            if (source === server.command) {
                const answer = String(data.stdout).trim();
                server.here = data["exit code"] === 0 && answer !== "";
                server.watching = server.here ? Number(answer) || 0 : 0;
            }
        }
    }
    readonly property Timer minute: Timer {
        interval: 60000
        repeat: true
        running: server.here
        onTriggered: server.ask()
    }
    Component.onCompleted: ask()
}
