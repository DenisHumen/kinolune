// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.plasma.workspace.keyboardlayout

// Keyboard layouts.
QtObject {
    readonly property KeyboardLayout keys: KeyboardLayout {}
    readonly property var list: keys.layoutsList
    readonly property int current: keys.layout
    readonly property string letters: list.length > 1 && list[current] ? short(list[current]) : ""

    // The letters people write themselves, not the code of a country.
    function short(layout) {
        return layout.displayName || ({ ru: "РУ", ua: "УК", us: "EN", gb: "EN" })[layout.shortName] || layout.shortName.slice(0, 3).toUpperCase();
    }
    function choose(index) { keys.layout = index; }
}
