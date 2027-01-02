// SPDX-License-Identifier: MPL-2.0
import org.kde.plasma.configuration

import "../ui/words.js" as Words

ConfigModel {
    ConfigCategory {
        name: Words.say("settings", Qt.locale().name)
        icon: "preferences-system-windows"
        source: "ConfigGeneral.qml"
    }
}
