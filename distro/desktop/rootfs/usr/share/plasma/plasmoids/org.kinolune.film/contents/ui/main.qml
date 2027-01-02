// SPDX-License-Identifier: MPL-2.0
//
// Film slot of the panel (DSN-078): docs/design/os-v3/panel/README.md, section 6. What plays now;
// if nothing does, what is not finished yet; if there is nothing of the kind, the library.
// Private modules: org.kde.plasma.private.mpris (BackendMpris.qml), org.kde.plasma.private.volume
// (BackendVolume.qml), org.kde.taskmanager (BackendWindow.qml), ours org.kinolune.programs
// (BackendState.qml). Without one of them the slot offers what the others know.
import QtQuick
import QtQuick.Layouts

import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

import org.kinolune.panel

import "words.js" as Words

PlasmoidItem {
    id: root

    readonly property var media: mediaLoader.item
    readonly property var app: appLoader.item
    readonly property var player: media?.player ?? null
    readonly property var film: app?.titles[0] ?? null
    readonly property bool unfinished: Plasmoid.configuration.showUnfinished && app?.slot === "shown"

    // playing (film or music), continue, library, empty, or nothing at all.
    readonly property string mode: app?.slot === "child" ? "none"
        : player && Plasmoid.configuration.showPlaying ? (music ? "music" : "film")
        : !unfinished ? "none" : film ? "continue" : app.empty ? "empty" : "library"
    readonly property bool playing: mode === "music" || mode === "film"
    readonly property bool own: player?.desktopEntry === "app.kinolune"
    // Ours gives an album to music and books only; others also have an artist for a video.
    readonly property bool music: player !== null && (player.album !== "" || (!own && player.artist !== "" && (player.canGoNext || player.canGoPrevious)))

    property int beat: 0 // once a minute, and when something changed
    readonly property real at: { beat; media?.position; media?.asked; media?.playing; return playing ? media.now() : 0; }
    readonly property real part: playing ? (media.length > 0 ? at / media.length : 0) : mode === "continue" ? film?.part ?? 0 : 0
    readonly property int minutesLeft: playing ? (media.length > 0 ? Math.max(1, Math.round((media.length - at) / 60e6)) : 0) : film?.minutes ?? 0

    readonly property string title: playing ? player.track : mode === "continue" ? film?.title ?? "" : mode === "empty" ? say("add") : say("library")
    readonly property string second: {
        if (mode === "music") {
            return player.artist || player.album;
        }
        if (mode === "film") {
            return minutesLeft > 0 ? say("left", minutesLeft) : player.artist || player.identity;
        }
        if (mode === "continue") {
            return !minutesLeft ? film?.line ?? "" : film?.line ? film.line + " · " + say("minutes", minutesLeft) : say("left", minutesLeft);
        }
        return say(mode === "empty" ? "addSub" : "librarySub");
    }
    readonly property string picture: playing ? player.artUrl : mode === "continue" && film?.picture ? "file://" + encodeURI(film.picture).replace(/#/g, "%23").replace(/\?/g, "%3F") : ""

    property string told: "" // the volume, for a moment in place of the second line

    readonly property Block block: Block {
        // Everything; without "back" and "forward"; without the text.
        sizes: ({ film: [340, 264, 122], music: [312, 236, 94], "continue": [264, 264, 122] })[root.mode] ?? [226, 226, 48]
    }
    Plasmoid.constraintHints: Plasmoid.CanFillArea
    // Not a binding: Plasma writes the status itself while the popup is open, and a binding would be gone.
    readonly property int wanted: mode === "none" ? PlasmaCore.Types.HiddenStatus : PlasmaCore.Types.ActiveStatus
    onWantedChanged: Plasmoid.status = wanted
    Component.onCompleted: Plasmoid.status = wanted
    Connections {
        target: Plasmoid
        function onStatusChanged() {
            if (Plasmoid.status !== root.wanted && !root.expanded) {
                Plasmoid.status = root.wanted;
            }
        }
    }
    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground
    preferredRepresentation: compactRepresentation
    toolTipMainText: title
    toolTipSubText: told || [mode === "film" ? player.artist : mode === "music" ? player.album : "", second].filter((t, i, all) => t && all.indexOf(t) === i).join("\n")
    activationTogglesExpanded: false
    Plasmoid.onActivated: act()

    function say(key, value) { return Words.say(key, Qt.locale().name, value); }

    // The whole slot: the player, or the film in Kinolune.
    function act() {
        if (playing) {
            expanded = !expanded;
        } else if (mode === "continue") {
            go("kinolune://item/" + encodeURIComponent(film.id));
        } else {
            app.start();
        }
    }
    // The ring.
    function turn() {
        if (playing) {
            media.playing && player.canPause ? player.Pause() : player.canPlay && player.Play();
        } else if (mode === "continue") {
            go(film.link);
        }
    }
    function go(link) {
        if (String(link).startsWith("kinolune://")) {
            Qt.openUrlExternally(link);
        }
    }
    function jump(seconds) {
        if (player?.canSeek) {
            player.Seek(seconds * 1e6);
            media.ask();
        }
    }
    function louder(by) {
        if (!playing) {
            return;
        }
        let now = sound.item?.change(by) ?? -1;
        if (now < 0) {
            if (own) {
                return; // our app answers only to the sound server
            }
            player.changeVolume(by, false);
            now = Math.round(player.volume * 100);
        }
        told = say("volume", now);
        quiet.restart();
    }
    onPlayingChanged: if (!playing) expanded = false
    onExpandedChanged: media?.ask()

    Loader { id: mediaLoader; source: "BackendMpris.qml" }
    Loader { id: appLoader; source: "BackendState.qml" }
    Loader {
        id: sound
        active: root.playing
        source: "BackendVolume.qml"
        Binding {
            target: sound.item
            property: "pid"
            value: root.player?.instancePid ?? 0
            when: sound.item !== null
        }
    }
    Timer {
        id: quiet
        interval: 1500
        onTriggered: root.told = ""
    }
    // The minutes that are left change with those of the clock, all on one picture of the panel.
    Timer {
        running: root.playing && root.media.playing
        interval: 1000
        repeat: true
        onRunningChanged: interval = 60050 - Date.now() % 60000
        onTriggered: {
            interval = 60050 - Date.now() % 60000;
            root.media.ask();
            root.beat++;
        }
    }

    compactRepresentation: Slot {
        Layout.minimumWidth: root.block.sizes[root.block.level]
        Layout.preferredWidth: Layout.minimumWidth
        Layout.maximumWidth: Layout.minimumWidth
    }
    fullRepresentation: Player {}
}
