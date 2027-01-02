// SPDX-License-Identifier: MPL-2.0
//
// The sound of one program (private module of plasma-pa): most players, ours too, do not let
// their volume be changed over MPRIS, but the sound server always does.
import QtQml

import org.kde.plasma.private.volume as Sound

QtObject {
    id: root

    property int pid: 0
    readonly property int whole: Sound.PulseAudio.NormalVolume

    // The new volume in per cent, or -1: this program has no sound of its own here.
    function change(by) {
        const mine = Array.from({ length: streams.count }, (_, i) => streams.objectAt(i)).filter(s => s?.pid === pid);
        if (pid === 0 || mine.length === 0) {
            return -1;
        }
        const to = Math.max(0, Math.min(1, Math.round((mine[0].model.Volume / whole + by) * 100) / 100));
        mine.forEach(s => s.model.Volume = Math.round(to * whole));
        return Math.round(to * 100);
    }

    readonly property Instantiator streams: Instantiator {
        model: Sound.SinkInputModel {}
        delegate: QtObject {
            required property var model
            readonly property int pid: Number(model.Client?.properties["application.process.id"] ?? 0)
        }
    }
}
