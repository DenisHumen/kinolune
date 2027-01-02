// SPDX-License-Identifier: MPL-2.0
// Our C++ part (distro/desktop/live-wallpaper). Loaded by name, so without it the
// wallpaper still works: a second screen then stays still and the small film is taken.
import QtQuick
import org.kinolune.livewallpaper as Kinolune

QtObject {
    readonly property var hardware: Kinolune.Hardware {}

    readonly property var power: Kinolune.ScreenPower {}

    function share(owner: QtObject): QtObject {
        return shareComponent.createObject(owner);
    }

    readonly property Component shareComponent: Component {
        Kinolune.FrameShare {}
    }
}
