// SPDX-License-Identifier: MPL-2.0
//
// What is in a window now, drawn by KWin through PipeWire. It exists only while a picture is shown.
import QtQuick

import org.kde.pipewire as PipeWire
import org.kde.taskmanager as TaskManager

PipeWire.PipeWireSourceItem {
    property string window
    nodeId: request.nodeId

    TaskManager.ScreencastingRequest {
        id: request
        uuid: window
    }
}
