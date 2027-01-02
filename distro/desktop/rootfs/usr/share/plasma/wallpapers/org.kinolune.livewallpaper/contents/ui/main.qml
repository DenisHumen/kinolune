// SPDX-License-Identifier: MPL-2.0
// Live wallpaper of Kinolune OS (DIST-059): a film rendered beforehand, that moves only while
// somebody can see it. From the bottom: the still picture, which is the first of the film; the
// last picture, when the decoder is given back; the film.
import QtQuick
import QtQuick.Window
import QtMultimedia
import org.kde.plasma.plasmoid

WallpaperItem {
    id: root

    readonly property string film: Films.id(configuration.Film)
    readonly property int speed: configuration.Speed
    readonly property int lines: Math.round(Math.min(width, height) * Screen.devicePixelRatio)
    readonly property VideoOutput output: video
    readonly property var sink: video.videoSink
    readonly property bool full: windows.full && !Machine.peek

    // Why this screen does not move, "" when it does.
    readonly property string rest: !film ? "nofilm" : !configuration.Moving ? "still" : Machine.noCard && !configuration.WithoutCard ? "nocard"
        : Machine.rest || (full ? "full" : windows.covered && !Machine.peek ? "covered" : Machine.off.includes(Screen.name) ? "off" : "")
    readonly property bool wants: Machine.asked && still.status !== Image.Loading && rest === ""

    property Player player: null

    onRestChanged: console.debug(Machine.log, "screen", Screen.name, "rests:", rest || "no")

    readonly property string key: film && configuration.Moving ? `${film}@${speed}` : ""
    onKeyChanged: choose()
    Component.onDestruction: if (player) Players.leave(player, root)
    Component.onCompleted: {
        loading = true; // the splash of Plasma waits for the picture
        choose();
    }

    function choose(): void {
        if ((player?.key ?? "") === key)
            return;
        if (player)
            Players.leave(player, root);
        forget();
        video.alive = false;
        player = key ? Players.join(key, root) : null;
    }

    // Keeps what the film shows now, a picture in the memory of the graphics card.
    function freeze(): void {
        if (!video.alive)
            return;
        last.taken = false;
        last.taking = true;
        last.scheduleUpdate();
    }

    // The film may go: its last picture is kept, or there is none.
    readonly property bool kept: !last.taking

    // Nothing is drawn on a screen that is off, so no picture can be kept: the still one stands in.
    function forget(): void {
        last.taking = last.taken = false;
    }

    Windows {
        id: windows
        anchors.fill: parent
    }

    Image {
        id: still
        anchors.fill: parent
        source: Films.ready ? Films.still(root.film) : ""
        sourceSize: Qt.size(root.width * Screen.devicePixelRatio, root.height * Screen.devicePixelRatio)
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        visible: video.opacity < 1
        retainWhileLoading: true
        onStatusChanged: {
            if (status === Image.Error && source !== Films.plain)
                source = Films.plain;
            if (status === Image.Ready || status === Image.Error)
                root.loading = false;
        }
    }

    ShaderEffectSource {
        id: last
        property bool taken: false
        property bool taking: false
        anchors.fill: parent
        sourceItem: video
        live: false
        // Out of sight behind the film while it takes the picture; invisible it would not take it.
        visible: taking || (taken && root.player !== null && video.opacity < 1)
        onScheduledUpdateCompleted: {
            taken = true;
            taking = false;
        }
    }

    VideoOutput {
        id: video
        // The film has given a picture since it was opened.
        property bool alive: false
        anchors.fill: parent
        fillMode: VideoOutput.PreserveAspectCrop
        opacity: 0
        // Over what was there before: the first picture of a film reaches the screen a moment after its signal.
        onAliveChanged: alive ? fade.restart() : (fade.stop(), opacity = 0)

        NumberAnimation {
            id: fade
            target: video
            property: "opacity"
            from: 0
            to: 1
            duration: 400
        }

        Connections {
            target: video.videoSink
            enabled: !video.alive
            function onVideoFrameChanged(): void {
                video.alive = (root.player?.playing ?? false) && video.sourceRect.width > 0;
            }
        }
        Connections {
            target: root.player?.media ?? null
            function onSourceChanged(): void {
                video.alive = false;
            }
        }
    }
}
