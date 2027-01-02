// SPDX-License-Identifier: MPL-2.0
// The windows over this screen: is one full screen (a film, a game), is the desktop covered.
import QtQuick
import QtQuick.Window
import QtQml.Models
import org.kde.taskmanager as TaskManager

Item {
    id: windows

    property bool full: false
    property bool covered: false

    // Less than this part of the screen in sight is not worth a decoder: the strip beside a panel.
    readonly property real enough: 0.1

    TaskManager.ActivityInfo {
        id: activities
    }

    // Of all screens: the place of a screen in QML changes without a word, so a filter by
    // screen would keep the place from before the screens were arranged.
    TaskManager.TasksModel {
        id: tasks
        groupMode: TaskManager.TasksModel.GroupDisabled
        sortMode: TaskManager.TasksModel.SortDisabled
        filterByCurrentVirtualDesktop: true
        filterByActivity: true
        activity: activities.currentActivity
        filterMinimized: true
        filterHidden: true
    }

    Instantiator {
        id: list
        model: tasks
        delegate: QtObject {
            required property var model
            readonly property bool real: model.IsWindow === true
            readonly property bool largest: model.IsMaximized === true
            readonly property bool full: model.IsFullScreen === true
            readonly property rect place: model.Geometry ?? Qt.rect(0, 0, 0, 0)
            onLargestChanged: later.start()
            onFullChanged: later.start()
            onPlaceChanged: later.start()
        }
        onObjectAdded: later.start()
        onObjectRemoved: later.start()
    }

    // A window on the move changes at every step.
    Timer {
        id: later
        interval: 250
        onTriggered: windows.look()
    }

    function look(): void {
        const area = Qt.rect(Screen.virtualX, Screen.virtualY, Screen.width, Screen.height);
        const found = [];
        for (let i = 0; i < list.count; i++) {
            const window = list.objectAt(i);
            if (window?.real)
                found.push(window);
        }
        const here = found.filter(window => inside(area, window.place.x + window.place.width / 2, window.place.y + window.place.height / 2));
        full = here.some(window => window.full);
        covered = here.some(window => window.full || window.largest) || hidden(area, found.map(window => window.place)) > 1 - enough;
    }

    function inside(r: rect, x: real, y: real): bool {
        return x >= r.x && x < r.x + r.width && y >= r.y && y < r.y + r.height;
    }

    // The part of the screen under the windows, from a grid of points.
    function hidden(area: rect, rects: var): real {
        const columns = 32, rows = 18;
        let under = 0;
        for (let i = 0; i < columns; i++) {
            for (let j = 0; j < rows; j++) {
                const x = area.x + area.width * (i + 0.5) / columns, y = area.y + area.height * (j + 0.5) / rows;
                if (rects.some(r => inside(r, x, y)))
                    under++;
            }
        }
        return under / (columns * rows);
    }
}
