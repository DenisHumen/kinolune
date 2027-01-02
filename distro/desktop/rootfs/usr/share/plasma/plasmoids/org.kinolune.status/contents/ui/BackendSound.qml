// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.plasma.private.volume

// Sound, of plasma-pa.
QtObject {
    id: sound

    readonly property var sink: PreferredDevice.sink
    readonly property bool present: Context.state === Context.State.Ready && sink !== null && sink.name !== "auto_null"
    readonly property int percent: present ? Math.round(sink.volume / PulseAudio.NormalVolume * 100) : 0
    readonly property bool muted: present && sink.muted
    readonly property int most: Math.max(config.raiseMaximumVolume ? 150 : 100, percent)
    readonly property string device: present ? title(sink, outputs.count) : ""
    readonly property int recording: recorders.count // programs that listen to a microphone now

    readonly property PulseObjectFilterModel outputs: PulseObjectFilterModel {
        filterOutInactiveDevices: true
        filterVirtualDevices: false
        sourceModel: SinkModel {}
    }
    readonly property PulseObjectFilterModel inputs: PulseObjectFilterModel {
        filterOutInactiveDevices: true
        filterVirtualDevices: true
        sourceModel: SourceModel {}
    }
    readonly property PulseObjectFilterModel programs: PulseObjectFilterModel {
        filters: [{ role: "VirtualStream", value: false }, { role: "Client", value: client => client?.name !== "libcanberra" }]
        sourceModel: SinkInputModel {}
    }
    readonly property PulseObjectFilterModel recorders: PulseObjectFilterModel {
        // A meter that only looks at the level, as in the settings, is no recording.
        filters: [{ role: "VirtualStream", value: false }, { role: "Corked", value: false }]
        sourceModel: SourceOutputModel {}
    }
    readonly property GlobalConfig config: GlobalConfig {}
    readonly property VolumeFeedback feedback: VolumeFeedback {}

    // The name of what is plugged in, when it is the only one; otherwise of the device.
    function title(device, count) {
        const port = device.ports?.[device.activePortIndex]?.description;
        return (count === 1 && port) || device.description || device.name || "";
    }
    function part(object) { return Math.round(object.volume / PulseAudio.NormalVolume * 100); }
    function put(object, value) {
        object.volume = Math.round(value / 100 * PulseAudio.NormalVolume);
        object.muted = value === 0;
    }
    function set(value) { if (present) put(sink, value); }
    function mute() { if (present) sink.muted = !sink.muted; }
    function click() { if (present && config.audioFeedback) feedback.play(sink.index); }
    // With the picture on the screen that the keys of the keyboard bring up, too.
    function up() { GlobalService.volumeUp(); }
    function down() { GlobalService.volumeDown(); }
    function silence() { GlobalService.globalMuteSinks(); }
}
