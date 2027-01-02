// SPDX-License-Identifier: MPL-2.0
// One film for one or several screens. It rests on its last picture, and after a while
// gives the decoder and its memory back.
import QtQuick
import QtMultimedia

QtObject {
    id: player

    required property string key
    property list<Item> screens: []

    // The film and its speed are the same for all screens of a player.
    readonly property string name: screens[0]?.film ?? ""
    readonly property real speed: (screens[0]?.speed ?? 100) / 100
    // Of several screens the largest decides.
    readonly property int lines: screens.reduce((most, screen) => Math.max(most, screen.lines), 0)
    readonly property bool wanted: screens.some(screen => screen.wants) && !screens.some(screen => screen.full)

    property bool failed: false
    readonly property bool playing: media.playbackState === MediaPlayer.PlayingState
    property int at: 0
    // 0 at rest, 1 at full speed: it starts and stops softly.
    property real pace: 0

    // Hands the pictures to the other screens. One for the life of the player, and gone with it.
    property var share: null

    // AV1 in 4K only where the graphics card decodes it. Otherwise the processor takes the small one,
    // and also when the large one is missing or broken.
    property bool small: false
    readonly property string file: lines > 1200 && Machine.hardware?.av1 && !small ? "2160" : "1080"

    onWantedChanged: wanted ? start() : stop()
    onFileChanged: reopen()
    onScreensChanged: spread()
    Component.onCompleted: if (wanted) start()
    Component.onDestruction: media.stop()

    function spread(): void {
        if (!share && screens.length > 1)
            share = Machine.helper?.share(player) ?? null;
        if (!share)
            return;
        share.from = screens[0]?.sink ?? null;
        share.to = screens.slice(1).map(screen => screen.sink);
    }

    function start(): void {
        if (failed || !wanted)
            return;
        release.stop();
        if (media.source.toString() === "") {
            console.debug(Machine.log, "open", key, file, "at", at);
            media.source = Films.film(name, file);
        } else {
            go();
        }
    }

    function go(): void {
        console.debug(Machine.log, "play", key);
        slowDown.stop();
        release.tries = 0;
        media.play();
        speedUp.restart();
    }

    function stop(): void {
        speedUp.stop();
        if (playing)
            slowDown.restart();
    }

    function close(): void {
        at = media.position;
        console.debug(Machine.log, "release", key, "at", at);
        media.stop();
        media.source = "";
    }

    // Another size of the same film, from the same place, over the still picture.
    // Without screens it is about to go: nothing is opened for the last moment.
    function reopen(): void {
        if (screens.length === 0 || media.source.toString() === "")
            return;
        screens.forEach(screen => screen.forget());
        close();
        start();
    }

    readonly property MediaPlayer media: MediaPlayer {
        videoOutput: player.screens[0]?.output ?? null
        loops: MediaPlayer.Infinite
        playbackRate: Math.max(0.1, Math.round(player.speed * player.pace * 20) / 20)
        onMediaStatusChanged: {
            if (mediaStatus === MediaPlayer.LoadedMedia && playbackState !== MediaPlayer.PlayingState && player.wanted) {
                if (player.at > 0)
                    position = player.at;
                player.go();
            }
        }
        onErrorOccurred: (error, text) => {
            console.warn(Machine.log, "the film does not play:", source, text);
            if (player.file === "2160")
                Qt.callLater(() => player.small = true);
            else
                player.failed = true;
        }
    }

    readonly property NumberAnimation speedUp: NumberAnimation {
        target: player
        property: "pace"
        to: 1
        duration: 1200
        easing.type: Easing.OutQuad
    }

    readonly property SequentialAnimation slowDown: SequentialAnimation {
        NumberAnimation {
            target: player
            property: "pace"
            to: 0.2
            duration: 500
            easing.type: Easing.OutQuad
        }
        ScriptAction {
            script: {
                player.media.pause();
                console.debug(Machine.log, "pause", player.key, "at", player.media.position);
                player.screens.forEach(screen => screen.freeze());
                player.release.restart();
            }
        }
    }

    // A decoder in 4K holds some hundred megabytes. Not at once: windows come and go.
    readonly property Timer release: Timer {
        interval: 20000
        onTriggered: {
            if (player.screens.every(screen => screen.kept) || ++tries > 3) {
                player.screens.filter(screen => !screen.kept).forEach(screen => screen.forget());
                player.close();
            } else {
                restart();
            }
        }
        property int tries: 0
    }
}
