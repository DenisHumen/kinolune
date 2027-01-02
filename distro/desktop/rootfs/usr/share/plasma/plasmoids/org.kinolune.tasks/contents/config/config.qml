// SPDX-License-Identifier: MPL-2.0
import org.kde.plasma.configuration

import org.kinolune.panel

import "../ui/words.js" as Words

ConfigModel {
    ConfigCategory {
        name: Speech.say(Words.words, Qt.locale().name, "settings")
        icon: "preferences-system-windows"
        source: "ConfigGeneral.qml"
    }
}
