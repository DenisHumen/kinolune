// SPDX-License-Identifier: MPL-2.0
//
// The only file that knows the private module of Plasma for players (MPRIS). It chooses the one
// that was started last, and lets go of it five minutes after a pause.
import QtQml

import org.kde.plasma.private.mpris as Mpris

QtObject {
    id: root

    readonly property var player: chosen?.player ?? null
    property QtObject chosen: null
    readonly property bool playing: chosen?.playing ?? false
    readonly property real length: player?.length ?? 0 // microseconds, 0: not known
    readonly property real position: chosen?.position ?? 0 // as of the moment "asked"
    readonly property real asked: chosen?.asked ?? 0

    // Where it is now: programs tell the position only when they are asked.
    function now() {
        const gone = playing ? (Date.now() - asked) * 1000 * (player?.rate || 1) : 0;
        return Math.max(0, length > 0 ? Math.min(length, position + gone) : position + gone);
    }
    function ask() { player?.updatePosition(); }

    function choose() {
        const all = Array.from({ length: watched.count }, (_, i) => watched.objectAt(i)).filter(p => p?.counts);
        const running = all.filter(p => p.playing);
        const best = (running.length ? running : all).reduce((best, p) => !best || p.since > best.since ? p : best, null);
        if (best || !chosen) {
            grace.stop();
            chosen = best;
        } else if (!grace.running) {
            grace.start();
        }
    }
    // Between two films a program is stopped for a moment: the slot does not blink.
    readonly property Timer grace: Timer {
        interval: 700
        onTriggered: root.chosen = null
    }

    readonly property Instantiator watched: Instantiator {
        model: Mpris.Mpris2Model {}
        onObjectAdded: root.choose()
        onObjectRemoved: Qt.callLater(root.choose)

        delegate: QtObject {
            id: one
            required property var model
            // The first row of the model is not a player but the choice of Plasma.
            readonly property var player: model.isMultiplexer ? null : model.container
            readonly property int status: player?.playbackStatus ?? Mpris.PlaybackStatus.Unknown
            readonly property bool playing: status === Mpris.PlaybackStatus.Playing
            readonly property bool counts: player !== null && player.track !== "" && player.canControl
                && (status === Mpris.PlaybackStatus.Playing || status === Mpris.PlaybackStatus.Paused && !old)
            property bool old: false
            property real since: 0 // when it was started or paused last
            property real position: 0
            property real asked: 0

            function mark() {
                since = Date.now();
                old = false;
                status === Mpris.PlaybackStatus.Paused ? wait.restart() : wait.stop();
                root.choose();
            }
            function heard() {
                position = player?.position ?? 0;
                asked = Date.now();
            }
            onStatusChanged: {
                // Until the program answers: what has played up to now.
                const now = Date.now();
                if (!playing && was) {
                    position += (now - asked) * 1000 * (player?.rate || 1);
                }
                asked = now;
                was = playing;
                mark();
            }
            property bool was: false
            onCountsChanged: root.choose()
            Component.onCompleted: {
                heard();
                mark();
                player?.updatePosition();
            }
            readonly property Timer wait: Timer {
                interval: 5 * 60 * 1000
                onTriggered: one.old = true
            }
            readonly property Connections told: Connections {
                target: one.player
                function onPositionChanged() { one.heard(); }
            }
        }
    }
}
